//
//  PreviewViewController.swift
//  PreviewExtension (mdpreview Quick Look appex)
//
//  The Quick Look preview principal class. It owns the FULL view hierarchy (Apple forbids
//  adding views to the QL chrome/toolbar), decides Path A (WKWebView) vs Path B (JSC pre-render),
//  drives the bridge handshake, and GUARANTEES a graceful outcome via a wall-clock watchdog +
//  a plain-text NSAttributedString safety net so the user always sees something.
//
//  Appex correctness rules honoured here (APPLICATION_EXTENSION_API_ONLY = YES):
//   - appearance comes from `self.view.effectiveAppearance` (observed via
//     `viewDidChangeEffectiveAppearance()`); NEVER `NSApp`;
//   - external links open via `extensionContext?.open`; if that no-ops they are disabled and
//     logged — NEVER `NSWorkspace` inside the appex;
//   - the webview loads via `loadFileURL`, denies all navigation, and talks over the bridge.
//

import Cocoa
import Quartz

final class PreviewViewController: NSViewController, QLPreviewingController {

    // MARK: - Render path (§8)
    //
    // v1 ALWAYS renders via Path A (the WKWebView). Path B (in-process JavaScriptCore
    // pre-render) is DISABLED — it is roadmap pending a killable helper process. A hot
    // `JSContext` loop / ReDoS cannot be interrupted from the watchdog thread, so a crafted
    // doc would keep burning CPU in the appex after the completion handler fires.
    // The bounding we DO have is: `DocumentLoader` hard-caps and
    // truncates the input before any byte reaches JS, the wall-clock watchdog cancels a stuck
    // render, and the plain-text `NSAttributedString` net always shows something.
    // `JSCPreRenderer` stays in-tree but UNREFERENCED here (and self-guarded off).

    /// Measured-constant placeholder (provisionally ~6 s, comfortably under the ~30 s QL timeout).
    private static let watchdogSeconds: TimeInterval = 6.0

    // MARK: - State

    private var completion: ((Error?) -> Void)?
    private var didComplete = false

    private var watchdog: DispatchWorkItem?
    private var host: WebPreviewHost?
    private var assetResolver: AssetResolver?
    private var pendingRequest: RenderRequest?
    private var fallbackText = ""

    /// The file THIS preview session is showing — the open-in-app handoff's identity
    /// (written to the App Group slot, never into the URL). Cleared per preview.
    private var previewedFileURL: URL?
    /// The one-line Open-With instruction banner (inside OUR view hierarchy — Apple
    /// forbids touching QL chrome). Kept for idempotent show / per-preview teardown.
    private var openInAppBanner: NSView?
    private let previewContentView = NSView()
    private var previewContentTopConstraint: NSLayoutConstraint?

    private var currentAppearance: Appearance = .light

    /// Generation token for the CURRENT preview session. The controller is reused across
    /// previews, so a slow prior `DocumentLoader.load` / watchdog / old `WebPreviewHost`
    /// callback can land AFTER the next preview started. Every async hop captures the
    /// generation it was started for and bails if `self.generation` has moved on; host
    /// delegate callbacks additionally require `host === self.host`.
    private var generation = UUID()

    /// True once the live `WebPreviewHost` for the CURRENT session has signalled `ready`.
    /// Appearance changes before ready must NOT call `setAppearance` (a pre-ready
    /// `callAsyncJavaScript` would fail and be mis-read as a render failure) — they update
    /// only `pendingRequest` so the first render carries the latest appearance.
    private var hostReady = false

    // MARK: - View

    override func loadView() {
        let container = AppearanceObservingView(frame: NSRect(x: 0, y: 0, width: 720, height: 920))
        container.autoresizingMask = [.width, .height]
        // `viewDidChangeEffectiveAppearance()` is an NSView hook (not on NSViewController), so the
        // container forwards it to us — never `NSApp`.
        container.onAppearanceChange = { [weak self] in self?.handleAppearanceChange() }
        previewContentView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(previewContentView)
        let contentTop = previewContentView.topAnchor.constraint(equalTo: container.topAnchor)
        previewContentTopConstraint = contentTop
        NSLayoutConstraint.activate([
            contentTop,
            previewContentView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            previewContentView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            previewContentView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        self.view = container
        // Sizing hint for the QL pane; a defined minimum keeps tiny docs usable.
        self.preferredContentSize = NSSize(width: 720, height: 920)
    }

    // MARK: - QLPreviewingController

    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        // The controller is reused across successive previews. If the PRIOR session's completion
        // is still pending, fire it EXACTLY ONCE before replacing it — `resetForNewPreview()`
        // would otherwise drop it on the floor and Quick Look would hang that handler.
        // `completeOnce` is idempotent, so this is a no-op when
        // the prior session already finished or on the very first preview.
        completeOnce(nil)

        // Reset ALL per-preview state before adopting the new handler — a stale
        // `didComplete`/watchdog/host from a prior preview would otherwise misfire.
        resetForNewPreview()

        // A fresh generation scopes every async hop of THIS preview; stale callbacks bail.
        let generation = UUID()
        self.generation = generation
        completion = handler
        previewedFileURL = url
        startWatchdog(generation: generation)

        // effectiveAppearance must be read on the main thread.
        let appearance = AppearanceResolver.resolve(from: view.effectiveAppearance)
        currentAppearance = appearance

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            self.prepare(url: url, appearance: appearance, generation: generation)
        }
    }

    // MARK: - Pipeline (off the main thread)

    private func prepare(url: URL, appearance: Appearance, generation: UUID) {
        let doc: LoadedDocument
        do {
            doc = try DocumentLoader.load(at: url)
        } catch DocumentLoadError.notDownloaded {
            finishWithMessage("This file is stored in iCloud and is still downloading. Try again in a moment.", generation: generation)
            return
        } catch {
            finishWithFallback(text: "", generation: generation)
            return
        }

        let settings = PreviewSettings.load()
        let surface = settings.lastUsedSurface ?? settings.defaultReadingSurface
        // Token comes from the shared factory: lowercased so it matches the URL host the
        // scheme handler sees (WebKit lowercases hosts) AND the JS validator's charset —
        // see AssetResolver (normalized lowercase compare).
        let token = RenderRequestFactory.makeRenderToken()
        let mermaidTheme = AppearanceResolver.mermaidTheme(for: appearance)
        let resolver = AssetResolver(documentURL: url, renderToken: token)

        // v1 always renders Path A. The input is already hard-capped/truncated by
        // `DocumentLoader`, so this is the "capped render" the over-budget guard relies on;
        // Path B / `JSCPreRenderer` is disabled.
        // The appex is hard read-only: always a reading view, editing/export denied,
        // web toolbar granted (QL forbids native chrome), revision pinned to 0.
        let webRequest = RenderRequestFactory.request(
            markdown: doc.text,
            inputTruncated: doc.truncated,
            view: ViewState(interaction: .reading, surface: surface),
            capabilities: HostCapabilities(editing: false, export: false, webToolbar: true),
            appearance: appearance,
            flavorProfile: settings.flavorProfile,
            theme: settings.theme,
            settings: settings.renderSettings,
            mermaidTheme: mermaidTheme,
            renderToken: token
        )

        DispatchQueue.main.async { [weak self] in
            self?.startWebPreview(webRequest: webRequest, resolver: resolver, fallbackText: doc.text, generation: generation)
        }
    }

    // MARK: - Web preview (main thread)

    private func startWebPreview(webRequest: RenderRequest, resolver: AssetResolver, fallbackText: String, generation: UUID) {
        // Bail if this preview was superseded while `prepare` ran off the main thread.
        guard generation == self.generation, !didComplete else { return }
        self.fallbackText = fallbackText
        self.assetResolver = resolver

        // An appearance change DURING the off-main-thread `DocumentLoader.load` updated
        // `currentAppearance`, but there was no `pendingRequest` yet for `handleAppearanceChange`
        // to fold it into, so the request built in `prepare` still carries the appearance captured
        // when this preview started. Re-stamp it from the latest `currentAppearance` here, on the
        // main thread, before it becomes the pending request, so the first render is never stale.
        var webRequest = webRequest
        webRequest.appearance = currentAppearance
        webRequest.mermaidTheme = AppearanceResolver.mermaidTheme(for: currentAppearance)
        self.pendingRequest = webRequest

        guard let webDir = Self.webDirectoryURL else {
            finishWithFallback(text: fallbackText, generation: generation)
            return
        }

        let host = WebPreviewHost(webDirectoryURL: webDir, assetResolver: resolver)
        host.delegate = self
        self.host = host

        let web = host.webView
        web.frame = previewContentView.bounds
        web.autoresizingMask = [.width, .height]
        previewContentView.addSubview(web)

        host.load()
    }

    // MARK: - Termination

    /// Clears every per-preview field so a reused controller starts each preview clean.
    /// Runs on the main thread (Quick Look calls
    /// `preparePreviewOfFile` there) BEFORE the new completion handler is adopted.
    private func resetForNewPreview() {
        watchdog?.cancel()
        watchdog = nil
        completion = nil
        didComplete = false
        hostReady = false
        host?.webView.removeFromSuperview()
        host = nil
        assetResolver = nil
        pendingRequest = nil
        fallbackText = ""
        previewedFileURL = nil
        dismissOpenInAppInstructionBanner()
        previewContentView.subviews.forEach { $0.removeFromSuperview() }
    }

    private func startWatchdog(generation: UUID) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, generation == self.generation else { return }
            self.finishWithFallback(text: self.fallbackText, generation: generation)
        }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchdogSeconds, execute: work)
    }

    private func completeOnce(_ error: Error?) {
        guard !didComplete else { return }
        didComplete = true
        watchdog?.cancel()
        watchdog = nil
        completion?(error)
        completion = nil
    }

    private func finishSuccess(height: Double, generation: UUID) {
        onMain { [weak self] in
            guard let self, generation == self.generation, !self.didComplete else { return }
            if height > 0 {
                self.preferredContentSize = NSSize(
                    width: max(self.preferredContentSize.width, 480),
                    height: min(max(height, 240), 4000)
                )
            }
            self.completeOnce(nil)
        }
    }

    /// The plain-text NSAttributedString safety net — always shows *something*.
    private func finishWithFallback(text: String, generation: UUID) {
        onMain { [weak self] in
            guard let self, generation == self.generation, !self.didComplete else { return }
            let body = text.isEmpty ? "This document could not be previewed." : text
            self.installPlainText(body)
            self.completeOnce(nil)
        }
    }

    private func finishWithMessage(_ message: String, generation: UUID) {
        onMain { [weak self] in
            guard let self, generation == self.generation, !self.didComplete else { return }
            self.installPlainText(message)
            self.completeOnce(nil)
        }
    }

    private func installPlainText(_ text: String) {
        host?.webView.removeFromSuperview()
        host = nil

        let scroll = NSScrollView(frame: previewContentView.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        let textView = NSTextView(frame: scroll.bounds)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 16, height: 16)
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.string = text
        textView.autoresizingMask = [.width]

        scroll.documentView = textView
        previewContentView.subviews.forEach { $0.removeFromSuperview() }
        previewContentView.addSubview(scroll)
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    // MARK: - Open-in-app instruction banner

    private static let openInAppBannerText =
        "To edit, open the file with MD Preview (right-click → Open With)"

    /// One-line native instruction shown when the `mdpreview://` activation cannot
    /// succeed (no extension context, `open` reported failure, or the previewed URL is
    /// a Quick Look temp copy the app would refuse). Lives INSIDE our own hierarchy —
    /// never the QL chrome — as its own row above the web preview; idempotent per preview.
    private func showOpenInAppInstructionBanner() {
        guard openInAppBanner?.superview == nil else { return }

        let banner = NSVisualEffectView()
        banner.material = .headerView
        banner.blendingMode = .withinWindow
        banner.translatesAutoresizingMaskIntoConstraints = false
        // A11y (M3): surface the instruction as one VoiceOver group element (the
        // effect view is otherwise invisible to accessibility) + an automation id.
        banner.setAccessibilityElement(true)
        banner.setAccessibilityRole(.group)
        banner.setAccessibilityLabel(Self.openInAppBannerText)
        banner.setAccessibilityIdentifier("mdpreview.appex.openInAppBanner")

        let label = NSTextField(labelWithString: Self.openInAppBannerText)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(label)

        let closeButton = NSButton()
        closeButton.target = self
        closeButton.action = #selector(dismissOpenInAppInstructionBanner)
        closeButton.isBordered = false
        closeButton.bezelStyle = .regularSquare
        closeButton.imagePosition = .imageOnly
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setAccessibilityLabel("Dismiss")
        closeButton.setAccessibilityIdentifier("mdpreview.appex.openInAppBanner.dismiss")
        if let image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Dismiss") {
            closeButton.image = image
            closeButton.contentTintColor = .tertiaryLabelColor
        } else {
            closeButton.title = "Close"
            closeButton.imagePosition = .noImage
        }
        banner.addSubview(closeButton)

        view.addSubview(banner)
        previewContentTopConstraint?.isActive = false
        let contentTop = previewContentView.topAnchor.constraint(equalTo: banner.bottomAnchor)
        previewContentTopConstraint = contentTop
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: view.topAnchor),
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            label.topAnchor.constraint(equalTo: banner.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -6),
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),

            closeButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -10),
            closeButton.widthAnchor.constraint(equalToConstant: 22),
            closeButton.heightAnchor.constraint(equalToConstant: 22),
            contentTop,
        ])
        openInAppBanner = banner
    }

    @objc private func dismissOpenInAppInstructionBanner() {
        openInAppBanner?.removeFromSuperview()
        openInAppBanner = nil
        previewContentTopConstraint?.isActive = false
        let contentTop = previewContentView.topAnchor.constraint(equalTo: view.topAnchor)
        previewContentTopConstraint = contentTop
        contentTop.isActive = true
    }

    // MARK: - Appearance changes

    private func handleAppearanceChange() {
        let appearance = AppearanceResolver.resolve(from: view.effectiveAppearance)
        guard appearance != currentAppearance else { return }
        currentAppearance = appearance

        // Fold the new appearance (+ derived mermaid theme) into the pending request so the
        // FIRST render already reflects it — whether or not the host is ready yet.
        if var request = pendingRequest {
            request.appearance = appearance
            request.mermaidTheme = AppearanceResolver.mermaidTheme(for: appearance)
            pendingRequest = request
        }

        // Only push a live appearance update once the host has signalled ready for THIS session.
        // Before ready, `callAsyncJavaScript` would fail and be mis-read as a render failure;
        // the updated `pendingRequest` above carries the appearance into the first render instead.
        if hostReady {
            host?.setAppearance(appearance)
        }
    }

    // MARK: - Bundle location

    /// `…/PreviewExtension.appex/Contents/Resources/web`.
    private static let webDirectoryURL: URL? = {
        Bundle(for: PreviewViewController.self).resourceURL?.appendingPathComponent("web", isDirectory: true)
    }()
}

// MARK: - WebPreviewHostDelegate

extension PreviewViewController: WebPreviewHostDelegate {

    func webPreviewHostDidBecomeReady(_ host: WebPreviewHost, schemaVersion: Int) {
        // Ignore a stale/foreign host's callback that raced past `resetForNewPreview`.
        guard host === self.host else { return }
        guard schemaVersion == BridgeContract.schemaVersion else {
            // The bundle's own guard also fires; fall back to plain text to be safe.
            finishWithFallback(text: fallbackText, generation: generation)
            return
        }
        // The host is ready for THIS session: future appearance changes may push live.
        hostReady = true
        if let request = pendingRequest {
            host.render(request)
        }
    }

    func webPreviewHost(_ host: WebPreviewHost, didRenderHeight height: Double) {
        guard host === self.host else { return }
        finishSuccess(height: height, generation: generation)
    }

    func webPreviewHost(_ host: WebPreviewHost, didFailStage stage: String, message: String) {
        guard host === self.host else { return }
        NSLog("[mdpreview] render error (%@): %@", stage, message)
        finishWithFallback(text: fallbackText, generation: generation)
    }

    func webPreviewHost(_ host: WebPreviewHost, didRequestOpen url: URL) {
        guard host === self.host else { return }
        // R2-M: open via the extension context; if unavailable / it no-ops, disable + log —
        // NEVER NSWorkspace inside the appex.
        guard let context = extensionContext else {
            NSLog("[mdpreview] external links open from MD Preview, not the preview")
            return
        }
        context.open(url) { success in
            if !success {
                NSLog("[mdpreview] could not open %@ (links open from MD Preview)", url.absoluteString)
            }
        }
    }

    func webPreviewHost(_ host: WebPreviewHost, didChangeMode view: ViewState) {
        guard host === self.host else { return }
        // Day-one persistence is appex-local UserDefaults via SettingsStore. Only the
        // SURFACE is persisted — editing state never is (and the appex never edits).
        SettingsStore.shared.lastUsedSurface = view.surface
    }

    func webPreviewHostDidRequestOpenInApp(_ host: WebPreviewHost) {
        guard host === self.host else { return }
        guard let fileURL = previewedFileURL else {
            NSLog("[mdpreview] open-in-app requested with no previewed file")
            return
        }

        // (a) Locked ordering: classify FIRST — a Quick Look
        //     temp copy gets the banner only, with NO pending write (a transient path
        //     in the slot would poison the next real handoff) and NO open attempt.
        //     A normal path is written to the App Group slot (identity NEVER in the
        //     URL — plan-locked) and VERIFIED by read-back before any activation;
        //     an unverified write falls back to the banner.
        switch QuickLookHandoff.prepareOpenInApp(path: fileURL.path) {
        case .showBanner:
            NSLog("[mdpreview] open-in-app: %@ is a Quick Look temp copy; showing Open-With instructions", fileURL.path)
            showOpenInAppInstructionBanner()
            return
        case .showBannerWriteFailed:
            NSLog("[mdpreview] open-in-app: pending-open write failed verification; showing Open-With instructions")
            showOpenInAppInstructionBanner()
            return
        case .attemptOpen:
            break
        }

        // (b) Best-effort app activation. `extensionContext.open` is NOT guaranteed to
        //     work from a Quick Look appex (spike); (c) any failure — nil context, nil
        //     URL, or a false completion — falls back to the in-content banner AND
        //     retracts the verified slot it just wrote (BOTH keys,
        //     path-matched so a newer preview's slot is never clobbered) — the
        //     activation the slot promised is not coming, and a stale slot would be
        //     replayed by the app's next unrelated launch.
        guard let context = extensionContext, let handoffURL = URL(string: "mdpreview://open") else {
            NSLog("[mdpreview] open-in-app: no extension context; showing Open-With instructions")
            QuickLookHandoff.clearPendingOpen(path: fileURL.path)
            showOpenInAppInstructionBanner()
            return
        }
        let generation = self.generation
        context.open(handoffURL) { [weak self] success in
            guard let self else { return }
            self.onMain {
                // Retract the dead slot on ANY reported failure — even a stale
                // (superseded-generation) one: the path match makes it safe.
                if !success {
                    QuickLookHandoff.clearPendingOpen(path: fileURL.path)
                }
                // A completion landing after the next preview started must not banner it.
                guard generation == self.generation, !success else { return }
                NSLog("[mdpreview] open-in-app: extensionContext.open reported failure; showing Open-With instructions")
                self.showOpenInAppInstructionBanner()
            }
        }
    }

    func webPreviewHost(_ host: WebPreviewHost, didApplyEdit edit: WebPreviewHost.AppliedEdit) {
        guard host === self.host else { return }
        // The appex is capability-locked read-only ({editing:false}); a web layer that
        // still posts editApplied is misbehaving — log and drop, never mutate anything.
        NSLog("[mdpreview] editApplied ignored by the read-only Quick Look host")
    }

    func webPreviewHost(_ host: WebPreviewHost, didLog level: String, message: String) {
        guard host === self.host else { return }
        NSLog("[mdpreview/web:%@] %@", level, message)
    }

    func webPreviewHost(_ host: WebPreviewHost, didDegradeNetworkPolicy reason: String) {
        guard host === self.host else { return }
        // The no-network WKContentRuleList failed to compile/install. We continue (CSP is
        // still enforced) but mark the session degraded and surface it in diagnostics. The
        // Self-Test target proves the rule list independently.
        NSLog("[mdpreview] DEGRADED: no-network content rule list unavailable (%@); continuing with CSP only", reason)
    }
}

// MARK: - Appearance-observing container

/// `viewDidChangeEffectiveAppearance()` is declared on `NSView`, not `NSViewController`, so the
/// controller's root view forwards the hook back to the controller.
private final class AppearanceObservingView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}

// MARK: - SettingsStore adapter

/// Narrow view over `Shared/SettingsStore.swift` — exactly what the appex reads to compose a
/// `RenderRequest`. `SettingsStore` owns App-Group JSON + appex-local last-used-mode storage.
private struct PreviewSettings {
    var flavorProfile: FlavorProfile
    var theme: ThemeSpec
    var renderSettings: RenderSettings
    var defaultReadingSurface: Surface
    var lastUsedSurface: Surface?

    static func load() -> PreviewSettings {
        let store = SettingsStore.shared
        let settings = store.load()
        return PreviewSettings(
            flavorProfile: settings.flavorProfile,
            theme: settings.themeSpec,
            renderSettings: settings.renderSettings,
            defaultReadingSurface: settings.defaultReadingSurface,
            lastUsedSurface: store.lastUsedSurface
        )
    }
}
