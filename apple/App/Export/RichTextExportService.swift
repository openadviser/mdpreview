//
//  RichTextExportService.swift
//  mdpreview — App/Export
//
//  DOCX/ODT export (v1.1 plan, "Export": best-effort, loud limits). Two stages:
//
//  1. `renderProfileHTML` — runs the SAME `generator.bundle.js` the JSC Path-B
//     pre-renderer uses, headlessly in an app-side JSContext, calling the pure
//     `renderRichTextHTML(markdown)` profile (math → TeX source, Mermaid → source
//     block, capped data:-only images). The app is unsandboxed and the call is
//     user-initiated, but the SAME hard input caps as `JSCPreRenderer` (which is
//     appex-target-only, hence mirrored constants + a golden test) gate entry:
//     over-cap input never reaches JSC. Call on a BACKGROUND queue.
//
//  2. `convert` — MAIN THREAD ONLY (AppKit requirement): the profile HTML crosses
//     the `NSAttributedString(html:)` importer boundary AFTER
//     `RichTextImportValidator` proves the zero-egress invariant + hard caps,
//     then serializes via `.officeOpenXML` (docx) / `.openDocument` (odt).
//

import AppKit
import JavaScriptCore

final class RichTextExportService {

    enum Failure: LocalizedError, Equatable {
        case bundleMissing
        case inputOverCap
        case jsException(String)
        case badResult
        case importRejected([String])
        case conversionFailed(String)

        var errorDescription: String? {
            switch self {
            case .bundleMissing:
                return "The bundled renderer is missing — reinstall MD Preview."
            case .inputOverCap:
                return "This document is too large to export as rich text."
            case .jsException(let message):
                return "The rich-text renderer failed: \(message)"
            case .badResult:
                return "The rich-text renderer produced no usable output."
            case .importRejected(let violations):
                return "Export blocked by the pre-import safety check:\n"
                    + violations.joined(separator: "\n")
            case .conversionFailed(let message):
                return "Rich-text conversion failed: \(message)"
            }
        }
    }

    struct ProfileResult: Equatable {
        let html: String
        let warnings: [String]
    }

    enum RichTextFormat {
        case docx
        case odt

        var documentType: NSAttributedString.DocumentType {
            switch self {
            case .docx: return .officeOpenXML
            case .odt: return .openDocument
            }
        }
    }

    // Hard caps applied BEFORE entering JSC — the SAME values as JSCPreRenderer
    // (PreviewExtension target; not linkable from the app, so mirrored here and
    // locked by RichTextExportTests.testInputCapsMirrorJSCPreRenderer).
    static let maxMarkdownBytes = 4 * 1024 * 1024
    static let maxEstimatedNodes = 60_000
    static let maxImageRefs = 400

    private let generatorURL: URL

    init(generatorURL: URL) {
        self.generatorURL = generatorURL
    }

    /// Convenience: locate `generator.bundle.js` inside the shared web bundle.
    static func locateGenerator() -> URL? {
        guard let webDir = BundleLocator.resolved().webDirectoryURL else { return nil }
        let url = webDir.appendingPathComponent("generator.bundle.js", isDirectory: false)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Stage 1: profile HTML (background queue)

    /// Renders the conservative rich-text profile headlessly. Synchronous — run on
    /// a background queue; a fresh JSVirtualMachine per call keeps renders isolated.
    func renderProfileHTML(markdown: String) throws -> ProfileResult {
        try Self.enforceInputCaps(markdown: markdown)

        guard let source = try? String(contentsOf: generatorURL, encoding: .utf8) else {
            throw Failure.bundleMissing
        }

        let vm = JSVirtualMachine()
        guard let context = JSContext(virtualMachine: vm) else { throw Failure.bundleMissing }

        var pendingException: String?
        context.exceptionHandler = { _, value in
            pendingException = value?.toString() ?? "unknown JS exception"
        }

        context.evaluateScript(source, withSourceURL: generatorURL)
        if let pendingException { throw Failure.jsException(pendingException) }

        context.setObject(markdown, forKeyedSubscript: "__mdpreviewMarkdown" as NSString)
        let script = """
        (function () {
          var api = globalThis.mdpreview;
          if (!api || typeof api.renderRichTextHTML !== 'function') {
            throw new Error('generator bundle missing mdpreview.renderRichTextHTML');
          }
          return JSON.stringify(api.renderRichTextHTML(__mdpreviewMarkdown));
        })()
        """
        let resultValue = context.evaluateScript(script)
        if let pendingException { throw Failure.jsException(pendingException) }

        guard let json = resultValue?.toString(),
              json != "undefined", json != "null",
              let data = json.data(using: .utf8) else {
            throw Failure.badResult
        }

        struct Wire: Codable {
            let html: String
            let warnings: [String]
        }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else {
            throw Failure.badResult
        }
        return ProfileResult(html: wire.html, warnings: wire.warnings)
    }

    /// Mirrors `JSCPreRenderer.enforceInputCaps` (same estimates, same bounds).
    static func enforceInputCaps(markdown: String) throws {
        guard markdown.utf8.count <= maxMarkdownBytes else { throw Failure.inputOverCap }
        // Count newline SCALARS, not Characters: Swift graphemes fuse "\r\n" into
        // ONE Character that != "\n", so a CRLF document would count ZERO lines and
        // sail past the node cap.
        let newlines = markdown.unicodeScalars.reduce(into: 0) { acc, scalar in
            if scalar == "\n" { acc += 1 }
        }
        guard newlines <= maxEstimatedNodes else { throw Failure.inputOverCap }
        var imageRefs = 0
        var previous: Character?
        for ch in markdown {
            if previous == "!" && ch == "[" { imageRefs += 1 }
            previous = ch
        }
        guard imageRefs <= maxImageRefs else { throw Failure.inputOverCap }
    }

    // MARK: - Stage 2: importer boundary (MAIN THREAD)

    /// Validator gate + `NSAttributedString(html:)` import + docx/odt serialization.
    /// MUST run on the main thread (AppKit's HTML importer requirement) — asserted.
    static func convert(profileHTML: String, to format: RichTextFormat) throws -> Data {
        dispatchPrecondition(condition: .onQueue(.main))

        let violations = RichTextImportValidator.violations(in: profileHTML)
        guard violations.isEmpty else { throw Failure.importRejected(violations) }

        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        let attributed: NSAttributedString
        do {
            attributed = try NSAttributedString(
                data: Data(profileHTML.utf8), options: options, documentAttributes: nil)
        } catch {
            throw Failure.conversionFailed(error.localizedDescription)
        }

        do {
            return try attributed.data(
                from: NSRange(location: 0, length: attributed.length),
                documentAttributes: [.documentType: format.documentType])
        } catch {
            throw Failure.conversionFailed(error.localizedDescription)
        }
    }
}
