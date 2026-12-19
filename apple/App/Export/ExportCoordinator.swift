//
//  ExportCoordinator.swift
//  mdpreview — App/Export
//
//  Orchestrates one export end-to-end for the focused document window (v1.1 M2b):
//  NSSavePanel (per-format UTType + suggested name) → format pipeline → post-export
//  WARNINGS SHEET or error alert. UI + capture stay on the main thread; assembly,
//  image inlining, the JSC rich-text render and every file write run off it — the
//  ONE mandated exception is the `NSAttributedString(html:)` import (main thread,
//  see RichTextExportService.convert).
//
//  Loud fidelity limits (blocking gate 8): every DOCX/ODT export ALWAYS shows the
//  fidelity note (math → TeX source, Mermaid → source text, plain code, simplified
//  tables) ahead of any per-item degradations; errors always surface as an NSAlert,
//  never silently.
//

import AppKit
import WebKit

@MainActor
final class ExportCoordinator {

    /// Everything a pipeline needs from the document window.
    struct Context {
        let window: NSWindow
        let document: MarkdownDocument
        let host: WebPreviewHost?
        let webDirectoryURL: URL?
        let renderToken: String
        /// The live preview resolver's frozen asset scope. Nil → HTML export reads it from
        /// the host webview's registered `AssetResolver` (`liveAssetScope(of:)`).
        let assetScope: AssetResolver.Scope?
        /// Web-capture preparation: the window flushes pending
        /// editor text, attaches the webview, pushes the temporary export render
        /// (rendered surface, light appearance) and awaits the rendered handshake,
        /// THEN calls back (nil = ready to capture). Runs after the save panel is
        /// confirmed and before any HTML/PDF capture.
        let prepareWebCapture: ((@escaping (Error?) -> Void) -> Void)?
        /// Restores the user's exact prior view state (surface, appearance, editor
        /// focus) after a web-capture export completes OR fails.
        let finishWebCapture: (() -> Void)?

        init(
            window: NSWindow,
            document: MarkdownDocument,
            host: WebPreviewHost?,
            webDirectoryURL: URL?,
            renderToken: String,
            assetScope: AssetResolver.Scope? = nil,
            prepareWebCapture: ((@escaping (Error?) -> Void) -> Void)? = nil,
            finishWebCapture: (() -> Void)? = nil
        ) {
            self.window = window
            self.document = document
            self.host = host
            self.webDirectoryURL = webDirectoryURL
            self.renderToken = renderToken
            self.assetScope = assetScope
            self.prepareWebCapture = prepareWebCapture
            self.finishWebCapture = finishWebCapture
        }
    }

    /// Seam for tests: presents the save panel as a sheet (production) or a stub.
    typealias SavePanelPresenter =
        @MainActor (NSSavePanel, NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void

    /// The standing DOCX/ODT fidelity note (gate 8 — always shown, docs mirror it).
    nonisolated static let richTextFidelityNote =
        "Word/OpenDocument export is best-effort: math becomes its TeX source, "
        + "Mermaid diagrams become their source text, code loses highlighting, "
        + "and tables are simplified."

    private var inFlight = false
    private let pdfService = PDFExportService()
    private let htmlService = HTMLExportService()
    private let presentSavePanel: SavePanelPresenter

    /// Single-flight state, observable by tests: true from the moment an export is
    /// ACCEPTED (before the save panel shows) until it cancels/completes/fails.
    var isExportInFlight: Bool { inFlight }

    init(presentSavePanel: @escaping SavePanelPresenter = { panel, window, handler in
        panel.beginSheetModal(for: window, completionHandler: handler)
    }) {
        self.presentSavePanel = presentSavePanel
    }

    // MARK: - Entry

    /// Returns false when the export was refused (another export — or its save
    /// panel — is still in flight, or the required webview is unavailable).
    @discardableResult
    func export(_ format: ExportFormat, context: Context) -> Bool {
        guard !inFlight else { NSSound.beep(); return false }

        if format.requiresWebView, context.host == nil || context.webDirectoryURL == nil {
            presentError(
                format,
                message: "The rendered preview is not available, so this format cannot be exported.",
                in: context.window)
            return false
        }

        // Single-flight from ENTRY: the panel itself is part of the export —
        // a second Export menu action while the panel is pending must be refused.
        inFlight = true

        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = Self.suggestedFilename(for: context.document, format: format)
        if let documentDir = context.document.fileURL?.deletingLastPathComponent() {
            panel.directoryURL = documentDir
        }

        presentSavePanel(panel, context.window) { [weak self] response in
            guard let self else { return }
            guard response == .OK, let destination = panel.url else {
                self.inFlight = false   // cancelled — release the gate
                return
            }
            self.begin(format, to: destination, context: context)
        }
        return true
    }

    static func suggestedFilename(for document: MarkdownDocument, format: ExportFormat) -> String {
        let base = (document.fileURL?.deletingPathExtension().lastPathComponent)
            ?? document.displayName
            ?? "Untitled"
        return "\(base).\(format.fileExtension)"
    }

    // MARK: - Pipelines

    /// Post-panel entry: web-capture formats first run the window's capture
    /// preparation (flush + attach + export render + rendered handshake — fixes
    /// 1+2); only then does the pipeline capture. Every terminal path — success,
    /// failure, failed preparation — restores the window via `finishWebCapture`.
    private func begin(_ format: ExportFormat, to destination: URL, context: Context) {
        guard format.requiresWebView, let prepare = context.prepareWebCapture else {
            run(format, to: destination, context: context)
            return
        }
        prepare { [weak self] error in
            guard let self else { return }
            if let error {
                context.finishWebCapture?()
                self.inFlight = false
                self.presentError(format, message: error.localizedDescription, in: context.window)
                return
            }
            self.run(format, to: destination, context: context)
        }
    }

    private func run(_ format: ExportFormat, to destination: URL, context: Context) {
        let finish: (Result<[String], Error>) -> Void = { [weak self] result in
            guard let self else { return }
            // Restore the user's exact prior view state BEFORE surfacing the
            // result sheet (success and failure alike).
            if format.requiresWebView { context.finishWebCapture?() }
            self.inFlight = false
            switch result {
            case .success(let warnings):
                self.presentWarnings(format, warnings: warnings, in: context.window)
            case .failure(let error):
                self.presentError(format, message: error.localizedDescription, in: context.window)
            }
        }

        switch format {
        case .html:
            guard let host = context.host, let webDir = context.webDirectoryURL else {
                finish(.failure(HTMLExportService.Failure.bundleMissing))
                return
            }
            let settings = SettingsStore.shared.load()
            htmlService.export(
                webView: host.webView,
                request: .init(
                    webDirectoryURL: webDir,
                    documentURL: context.document.fileURL,
                    renderToken: context.renderToken,
                    title: Self.exportTitle(for: context.document),
                    themeId: settings.themeSpec.id,
                    customCss: settings.themeSpec.customCss,
                    destination: destination,
                    assetScope: context.assetScope ?? Self.liveAssetScope(of: host.webView)),
                completion: finish)

        case .pdf:
            guard let host = context.host else {
                finish(.failure(PDFExportService.Failure.notReady("no rendered preview")))
                return
            }
            pdfService.export(
                webView: host.webView, window: context.window, to: destination, completion: finish)

        case .docx:
            runRichText(.docx, to: destination, context: context, finish: finish)
        case .odt:
            runRichText(.odt, to: destination, context: context, finish: finish)
        }
    }

    /// DOCX/ODT: JSC profile render OFF main → validator + importer ON main (the
    /// mandated exception) → write OFF main → sheet on main.
    private func runRichText(
        _ richFormat: RichTextExportService.RichTextFormat,
        to destination: URL,
        context: Context,
        finish: @escaping (Result<[String], Error>) -> Void
    ) {
        guard let generatorURL = RichTextExportService.locateGenerator() else {
            finish(.failure(RichTextExportService.Failure.bundleMissing))
            return
        }
        let markdown = context.document.markdownText

        DispatchQueue.global(qos: .userInitiated).async {
            // Construct the non-Sendable JSC-backed service on the queue that owns
            // and uses it; only the Sendable URL crosses the concurrency boundary.
            let service = RichTextExportService(generatorURL: generatorURL)
            let profile: RichTextExportService.ProfileResult
            do {
                profile = try service.renderProfileHTML(markdown: markdown)
            } catch {
                DispatchQueue.main.async { finish(.failure(error)) }
                return
            }
            DispatchQueue.main.async {
                // Importer boundary: validator + NSAttributedString(html:) — main
                // thread only, cannot be cancelled, hence everything gated before it.
                let data: Data
                do {
                    data = try RichTextExportService.convert(
                        profileHTML: profile.html, to: richFormat)
                } catch {
                    finish(.failure(error))
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        try data.write(to: destination, options: .atomic)
                        // Gate 8: the fidelity note ALWAYS leads the rich-text sheet.
                        let warnings = [ExportCoordinator.richTextFidelityNote] + profile.warnings
                        DispatchQueue.main.async { finish(.success(warnings)) }
                    } catch {
                        DispatchQueue.main.async {
                            finish(.failure(RichTextExportService.Failure.conversionFailed(
                                error.localizedDescription)))
                        }
                    }
                }
            }
        }
    }

    /// The FROZEN scope of the `AssetResolver` serving `mdpreview-asset:` in `webView` — the
    /// exact root + base the open preview streams from. Export uses it instead of
    /// re-discovering the scope from the document URL (a vault marker or symlink created after
    /// the window opened must not widen what export embeds). Nil when no resolver is registered.
    static func liveAssetScope(of webView: WKWebView) -> AssetResolver.Scope? {
        (webView.configuration.urlSchemeHandler(forURLScheme: AssetResolver.scheme) as? AssetResolver)?
            .frozenScope
    }

    static func exportTitle(for document: MarkdownDocument) -> String {
        document.displayName ?? document.fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }

    // MARK: - Result surfacing

    /// Cap on individually listed warnings in the sheet body (the rest collapse
    /// into one "… and N more" line).
    static let warningsSheetListCap = 20

    /// The warnings sheet's title line. Pure/static so the composition VoiceOver
    /// reads is unit-testable headlessly (M3 a11y).
    static func warningsSheetTitle(_ format: ExportFormat, count: Int) -> String {
        "Exported \(format.displayName) with \(count) note\(count == 1 ? "" : "s")"
    }

    /// The warnings sheet's body: one bulleted line per warning (VoiceOver reads
    /// the whole informative text as a single static text — line-per-warning keeps
    /// each degradation distinct when read), truncated past the cap. Pure/static
    /// for the headless tests (M3 a11y).
    static func warningsSheetBody(_ warnings: [String]) -> String {
        let shown = warnings.prefix(warningsSheetListCap).map { "• \($0)" }
        let truncated = warnings.count > warningsSheetListCap
            ? ["… and \(warnings.count - warningsSheetListCap) more"] : []
        return (shown + truncated).joined(separator: "\n")
    }

    /// Post-export sheet: silent on a clean export, otherwise EVERY degradation is
    /// listed (truncated past 20 lines) — fidelity loss is never invisible.
    /// A11y: NSAlert exposes `messageText`/`informativeText` as accessibility
    /// static texts natively, so the full warning list is VoiceOver-readable.
    private func presentWarnings(_ format: ExportFormat, warnings: [String], in window: NSWindow) {
        guard !warnings.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = Self.warningsSheetTitle(format, count: warnings.count)
        alert.informativeText = Self.warningsSheetBody(warnings)
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    private func presentError(_ format: ExportFormat, message: String, in window: NSWindow) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "\(format.displayName) export failed"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }
}
