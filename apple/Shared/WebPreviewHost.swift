//
//  WebPreviewHost.swift
//  mdpreview — Shared (compiled into the app AND the Quick Look appex)
//
//  Owns the WKWebView and the Native <-> Web bridge. Extension-API-only: the appex target
//  compiles this with APPLICATION_EXTENSION_API_ONLY=YES, so nothing here may touch
//  NSApp/NSWorkspace — it is the DELEGATE that diverges per host (the appex opens links via
//  `extensionContext?.open`, the app document window via `NSWorkspace`).
//   - Native -> Web uses `callAsyncJavaScript(_:arguments:in:contentWorld:)` (macOS 13+) with
//     STRUCTURED arguments — never string-concatenated `evaluateJavaScript`.
//   - Web -> Native arrives on the `mdHost` `WKScriptMessageHandler`; messages are decoded
//     into `HostMessage` and routed to the delegate.
//   - Content loads via `loadFileURL(_:allowingReadAccessTo:)` scoped to the bundle `web/`
//     dir (never `loadHTMLString(baseURL:nil)`).
//   - The `mdpreview-asset:` scheme handler is registered on the configuration (must happen
//     before the webview is created), bound to the current render's `AssetResolver`.
//   - The navigation/UI delegates DENY every top-level navigation and every new window;
//     external links arrive as `openURL` messages and are routed to the controller.
//

import WebKit

protocol WebPreviewHostDelegate: AnyObject {
    func webPreviewHostDidBecomeReady(_ host: WebPreviewHost, schemaVersion: Int)
    func webPreviewHost(_ host: WebPreviewHost, didRenderHeight height: Double)
    func webPreviewHost(_ host: WebPreviewHost, didFailStage stage: String, message: String)
    func webPreviewHost(_ host: WebPreviewHost, didRequestOpen url: URL)
    func webPreviewHost(_ host: WebPreviewHost, didChangeMode view: ViewState)
    /// The user asked to open the previewed file in the MD Preview app (appex toolbar
    /// affordance, M2a). The appex handles this best-effort; hosts may log-and-ignore.
    func webPreviewHostDidRequestOpenInApp(_ host: WebPreviewHost)
    /// A committed block edit arrived from the web editor (`editApplied`). Hosts MUST
    /// validate `documentRevision` + line bounds against their canonical buffer BEFORE any
    /// mutation (the revision is the authoritative staleness key); read-only hosts (appex)
    /// log and drop it.
    func webPreviewHost(_ host: WebPreviewHost, didApplyEdit edit: WebPreviewHost.AppliedEdit)
    func webPreviewHost(_ host: WebPreviewHost, didLog level: String, message: String)
    /// The no-network `WKContentRuleList` could not be compiled/installed. The preview
    /// still loads — CSP remains the primary defense — but the native belt-and-suspenders is
    /// absent, so the controller surfaces this in diagnostics and marks the session degraded.
    func webPreviewHost(_ host: WebPreviewHost, didDegradeNetworkPolicy reason: String)
    /// A mutable block edit opened in the web editor (`editBlockStarted`; 0-based,
    /// end-exclusive `[start, end)` source lines). Drives the app window's
    /// `webEditBusy` gating (P0.7); read-only hosts use the default no-op.
    func webPreviewHost(_ host: WebPreviewHost, didStartEditBlock start: Int, end: Int)
    /// The open block edit was cancelled (Escape / clean blur — `editBlockCancelled`).
    /// A cancel triggers NO render, so this is a load-bearing `webEditBusy` clear
    /// edge; read-only hosts use the default no-op.
    func webPreviewHostDidCancelEditBlock(_ host: WebPreviewHost)
}

/// Block-edit lifecycle is meaningful only to the app document window (P0.7 webEditBusy
/// tracking). The read-only hosts — QL appex, settings live preview — keep compiling
/// unchanged via these no-ops; they never receive the messages in practice (their
/// capability gates suppress editing entirely).
extension WebPreviewHostDelegate {
    func webPreviewHost(_ host: WebPreviewHost, didStartEditBlock start: Int, end: Int) {}
    func webPreviewHostDidCancelEditBlock(_ host: WebPreviewHost) {}
}

/// Decoded result of `window.mdpreview.settleEdits()` (P0.8). `pending` covers a commit
/// already in flight when settle was called — the caller (save/detach) must wait on THAT
/// editId; a boolean would let ⌘S in the ghost window silently write pre-edit bytes
/// `.unavailable` = there is no live editor to settle: the API is missing (bundle
/// drift) or its reply is undecodable. Callers proceed PERMISSIVELY — an old bundle
/// has no ghost/commit machinery, so there is nothing in flight to wait on. A
/// settle call that FAILED is not an outcome: see `SettleEditsCallResult`.
enum SettleEditsOutcome: Equatable {
    /// Web-cycle phase carried by `pending` (contract v2: 'committing' | 'applying').
    /// The phase describes the viewer. An unrelated push can start applying
    /// while the original edit still awaits its native verdict.
    enum PendingPhase: String, Equatable {
        case committing
        case applying
    }

    case idle
    case cancelled
    case posted(editId: String)
    case pending(editId: String, phase: PendingPhase)
    case unavailable
}

/// One `settleEdits` call as the explicit Save / Duplicate commands see it: either
/// the viewer answered (or no live editor exists — `.settled(.unavailable)`), or the
/// call to a live editor failed (a JavaScript exception, a WebKit evaluation error).
/// After a failed call the editor's state is unknown, so those commands fail
/// recoverably instead of writing or copying the buffer. The detach path keeps the
/// permissive `SettleEditsOutcome` mapping (`.unavailable`): it writes no bytes.
enum SettleEditsCallResult: Equatable {
    case settled(SettleEditsOutcome)
    case callFailed
}

final class WebPreviewHost: NSObject {

    /// Decoded payload of a web `editApplied` message, forwarded verbatim to the delegate.
    /// Line range is 0-based, end-exclusive, full-document (contract v2 locked semantics).
    struct AppliedEdit: Equatable {
        let editId: String
        let renderToken: String
        let documentRevision: Int
        let startLine: Int
        let endLine: Int
        let text: String
    }

    let webView: WKWebView
    weak var delegate: WebPreviewHostDelegate?

    private let webDirectoryURL: URL
    private let previewHTMLURL: URL
    // Retained so the configuration's strong reference isn't the only owner.
    private let assetResolver: AssetResolver

    private static let messageName = "mdHost"

    /// True once the no-network `WKContentRuleList` compiled AND installed. When false after
    /// `load()`, the native subresource block is absent and the session is running CSP-only
    /// (degraded) — surfaced to the delegate via `didDegradeNetworkPolicy`.
    private(set) var noNetworkRuleListActive = false

    /// - Parameters:
    ///   - webDirectoryURL: the bundled `…/Resources/web` directory.
    ///   - assetResolver: the per-render asset handler (bound to one root + token).
    ///   - suppressesFirstPaintFlash: N2 first-paint polish, APP DOCUMENT WINDOW ONLY
    ///     (defaulted so the QL appex + settings preview callers stay byte-identical —
    ///     plan M10). When enabled the webview starts HIDDEN (the controller reveals it
    ///     on the first `rendered` handshake), draws no background of its own, and
    ///     suppresses incremental rendering — so the user never sees WebKit's white
    ///     pre-render flash over a dark window.
    init(webDirectoryURL: URL, assetResolver: AssetResolver, suppressesFirstPaintFlash: Bool = false) {
        self.webDirectoryURL = webDirectoryURL
        self.previewHTMLURL = webDirectoryURL.appendingPathComponent("preview.html")
        self.assetResolver = assetResolver

        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(assetResolver, forURLScheme: AssetResolver.scheme)
        // No network of any kind; suppress autoplay-style affordances. N2: incremental
        // rendering off means WebKit only ever paints a COMPLETE first frame (no
        // partial white paint); appex/QL callers keep the historical `false`.
        configuration.suppressesIncrementalRendering = suppressesFirstPaintFlash

        let controller = WKUserContentController()
        controller.addUserScript(WebPreviewHost.hostShimUserScript())
        configuration.userContentController = controller

        self.webView = WKWebView(frame: .zero, configuration: configuration)

        super.init()

        if suppressesFirstPaintFlash {
            // N2 tradeoff, documented: `drawsBackground` is NOT public API on macOS
            // WKWebView — KVC to the long-standing WebKit-internal property is the
            // community-established knob (Apple's own recommendation predates the
            // public iOS `isOpaque` path). COSMETIC-ONLY: if a future WebKit drops the
            // key this throws nothing user-visible away — worst case the white flash
            // returns; nothing functional depends on it. The window's themed
            // background shows through until the page paints.
            webView.setValue(false, forKey: "drawsBackground")
            // Hidden until the first `rendered` handshake — the CONTROLLER flips it in
            // didRenderHeight (controller-side is cleaner than a host hook: the
            // controller already owns the handshake edge for export + busy tracking).
            webView.isHidden = true
        }

        // Weak proxy breaks the controller -> handler -> self retain cycle.
        controller.add(WeakScriptMessageHandler(self), name: WebPreviewHost.messageName)

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
    }

    // MARK: - Lifecycle

    /// Compiles + installs the no-network content-rule list, THEN loads `preview.html`,
    /// granting read access only to the bundle `web/` directory. Loading after the rule list
    /// is in place guarantees the block applies to the document's first subresource fetch.
    func load() {
        Self.compileNoNetworkRuleList { [weak self] ruleList, error in
            guard let self else { return }
            if let ruleList {
                self.webView.configuration.userContentController.add(ruleList)
                self.noNetworkRuleListActive = true
            } else {
                // Fail OPEN (CSP stays the primary defense) but surface the degradation so the
                // controller can flag it in diagnostics.
                self.noNetworkRuleListActive = false
                let reason = error?.localizedDescription ?? "WKContentRuleListStore unavailable"
                self.delegate?.webPreviewHost(self, didDegradeNetworkPolicy: reason)
            }
            self.webView.loadFileURL(self.previewHTMLURL, allowingReadAccessTo: self.webDirectoryURL)
        }
    }

    // MARK: - No-network defense-in-depth

    private static let noNetworkRuleListIdentifier = "mdpreview-block-network-v1"

    /// Blocks EVERY `http(s)` resource load. Pure file:// and `mdpreview-asset://` traffic is
    /// untouched.
    private static let noNetworkRuleListJSON = """
    [
      { "trigger": { "url-filter": "^https?://" }, "action": { "type": "block" } }
    ]
    """

    /// Compiles (WebKit caches by identifier) a `WKContentRuleList` that blocks all http(s)
    /// subresource loads — defense-in-depth BEYOND the CSP, so a crafted document's remote
    /// `<img>`/`<script>` never reaches the network even if the CSP is somehow bypassed.
    /// On compile failure we still load (the CSP remains the primary
    /// defense) and log. Self-test fixture (owned by the App/Self-Test target): a sample doc
    /// carrying a remote `<img src="https://…">` + remote `<script>` must render with ZERO
    /// network egress — proving this rule list (and the CSP) hold.
    private static func compileNoNetworkRuleList(_ completion: @escaping (WKContentRuleList?, Error?) -> Void) {
        guard let store = WKContentRuleListStore.default() else {
            completion(nil, nil)
            return
        }
        store.compileContentRuleList(
            forIdentifier: noNetworkRuleListIdentifier,
            encodedContentRuleList: noNetworkRuleListJSON
        ) { ruleList, error in
            if let error {
                NSLog("[mdpreview] no-network rule list compile failed: %@", error.localizedDescription)
            }
            if Thread.isMainThread {
                completion(ruleList, error)
            } else {
                DispatchQueue.main.async { completion(ruleList, error) }
            }
        }
    }

    // MARK: - Native -> Web

    /// Sends a full render request to `window.mdpreview.renderDocument(req)`.
    func render(_ request: RenderRequest) {
        let argument: Any
        do {
            argument = try Self.jsonObject(from: request)
        } catch {
            delegate?.webPreviewHost(self, didFailStage: "encode", message: "\(error)")
            return
        }
        callAsync("window.mdpreview.renderDocument(req); return true;", arguments: ["req": argument])
    }

    func setMode(_ view: ViewState) {
        callAsync(
            "window.mdpreview.setMode(view); return true;",
            arguments: ["view": ["interaction": view.interaction.rawValue, "surface": view.surface.rawValue]]
        )
    }

    func setAppearance(_ appearance: Appearance) {
        callAsync("window.mdpreview.setAppearance(a); return true;", arguments: ["a": appearance.rawValue])
    }

    /// Replaces the viewer's markdown wholesale, stamping the host buffer's NEW
    /// authoritative revision so subsequent web messages echo it, AND the ViewState
    /// the re-render must apply (the flush carries the TARGET view, so a
    /// mode switch never races a separate `setMode` call). Positional order is the
    /// locked TS signature: `applyDocumentText(markdown, documentRevision, view)`.
    /// App document host only — the read-only appex never calls this.
    func applyDocumentText(markdown: String, documentRevision: Int, view: ViewState) {
        callAsync(
            "window.mdpreview.applyDocumentText(markdown, documentRevision, view); return true;",
            arguments: [
                "markdown": markdown,
                "documentRevision": documentRevision,
                "view": ["interaction": view.interaction.rawValue, "surface": view.surface.rawValue],
            ]
        )
    }

    /// P0.8: asks the viewer to settle any open/in-flight block edit and reports the
    /// STRUCTURED result (`{status, editId?, phase?}` → `SettleEditsOutcome`). The
    /// `typeof` guard (bundle drift) and an undecodable shape map to `.unavailable`;
    /// a failed call maps to `.unavailable` here too, because the detach path (P0.3)
    /// detaches either way. Save and Duplicate use `settleEditsReportingCallFailure`,
    /// which keeps the failure distinct.
    /// Never routed through `callAsync`: an advisory/settle failure must not fire
    /// `didFailStage` (which the document window couples to export-wait failure).
    func settleEdits(completion: @escaping (SettleEditsOutcome) -> Void) {
        settleEditsReportingCallFailure { result in
            switch result {
            case .settled(let outcome):
                completion(outcome)
            case .callFailed:
                completion(.unavailable)
            }
        }
    }

    /// `settleEdits` with call failures kept distinct (`SettleEditsCallResult`).
    func settleEditsReportingCallFailure(completion: @escaping (SettleEditsCallResult) -> Void) {
        let body = """
        if (!window.mdpreview || typeof window.mdpreview.settleEdits !== 'function') { return null; }
        return await window.mdpreview.settleEdits();
        """
        webView.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { [weak self] result in
            if case .failure(let error) = result, let self {
                self.delegate?.webPreviewHost(
                    self, didLog: "warn", message: "settleEdits failed: \(error)")
            }
            completion(Self.settleEditsCallResult(from: result))
        }
    }

    /// Maps one `settleEdits` evaluation. A success decodes through
    /// `settleEditsOutcome(fromJSValue:)`. A failure is `.callFailed` unless the web
    /// content process is gone (terminated, or the web view invalidated): then no
    /// live editor exists and nothing in flight can still reach the buffer, so it is
    /// `.settled(.unavailable)` and the command proceeds.
    static func settleEditsCallResult(from result: Result<Any, Error>) -> SettleEditsCallResult {
        switch result {
        case .success(let value):
            return .settled(settleEditsOutcome(fromJSValue: value))
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == WKError.errorDomain,
               nsError.code == WKError.Code.webContentProcessTerminated.rawValue
                || nsError.code == WKError.Code.webViewInvalidated.rawValue {
                return .settled(.unavailable)
            }
            return .callFailed
        }
    }

    /// Decodes the structured `settleEdits()` return. Anything that is not a
    /// well-formed `{status, editId?, phase?}` object — nil/NSNull (typeof-guard
    /// miss), unknown status, `posted`/`pending` without an editId — is
    /// `.unavailable`. A missing phase still leaves a pending edit to confirm.
    static func settleEditsOutcome(fromJSValue value: Any?) -> SettleEditsOutcome {
        guard let dict = value as? [String: Any],
              let status = dict["status"] as? String else {
            return .unavailable
        }
        switch status {
        case "idle":
            return .idle
        case "cancelled":
            return .cancelled
        case "posted":
            guard let editId = dict["editId"] as? String, !editId.isEmpty else { return .unavailable }
            return .posted(editId: editId)
        case "pending":
            guard let editId = dict["editId"] as? String, !editId.isEmpty else { return .unavailable }
            let phase = (dict["phase"] as? String)
                .flatMap(SettleEditsOutcome.PendingPhase.init(rawValue:)) ?? .committing
            return .pending(editId: editId, phase: phase)
        default:
            return .unavailable
        }
    }

    /// Advisory outcome channel: tells the viewer how the host's validator
    /// judged an `editApplied` ("applied" | "rejected" | "duplicate" | "failed") so it
    /// can feed `role="status"` announcement text. FIRE AND FORGET, typeof-guarded
    /// (bundle drift): it races the apply push and must NEVER gate state — ghost
    /// disposal and queue-drop on the web side gate on documentRevision, not on this.
    func notifyEditOutcome(editId: String, outcome: String) {
        let body = """
        if (window.mdpreview && typeof window.mdpreview.notifyEditOutcome === 'function') {
          window.mdpreview.notifyEditOutcome(editId, outcome);
        }
        return true;
        """
        webView.callAsyncJavaScript(
            body,
            arguments: ["editId": editId, "outcome": outcome],
            in: nil,
            in: .page
        ) { [weak self] result in
            // Advisory: log-only on failure (never didFailStage — see settleEdits).
            if case .failure(let error) = result, let self {
                self.delegate?.webPreviewHost(
                    self, didLog: "warn", message: "notifyEditOutcome failed: \(error)")
            }
        }
    }

    private func callAsync(_ body: String, arguments: [String: Any]) {
        let completion: (Result<Any, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result {
                self.delegate?.webPreviewHost(self, didFailStage: "callAsyncJavaScript", message: "\(error)")
            }
        }
        webView.callAsyncJavaScript(
            body,
            arguments: arguments,
            in: nil,
            in: .page,
            completionHandler: completion
        )
    }

    /// Encodes a `Codable` request into a JSON-object tree (`[String: Any]`) suitable for
    /// `callAsyncJavaScript` structured arguments — no string concatenation.
    private static func jsonObject(from request: RenderRequest) throws -> Any {
        let data = try JSONEncoder().encode(request)
        return try JSONSerialization.jsonObject(with: data, options: [])
    }

    // MARK: - Injected window.host shim (the documented platform seam)

    /// Defines `window.host` at document start, wired to `webkit.messageHandlers.mdHost`.
    /// The shipped `viewer.bundle.js` installs its own internal shim, so this is belt-and-
    /// suspenders that satisfies the host-contract `window.host` seam for any consumer that
    /// reads it; it never competes (the viewer uses its own reference).
    private static func hostShimUserScript() -> WKUserScript {
        let js = """
        (function () {
          if (window.host) { return; }
          function post(message) {
            try { window.webkit.messageHandlers.mdHost.postMessage(message); } catch (e) {}
          }
          window.host = {
            notifyReady: function (m) { post(m); },
            notifyRendered: function (m) { post(m); },
            notifyError: function (m) { post(m); },
            openExternal: function (url) { post({ type: 'openURL', url: url }); },
            notifyModeChanged: function (view) { post({ type: 'modeChanged', view: view }); },
            notifyEditApplied: function (m) { post(m); },
            notifyEditBlockStarted: function (start, end) { post({ type: 'editBlockStarted', start: start, end: end }); },
            notifyEditBlockCancelled: function () { post({ type: 'editBlockCancelled' }); },
            requestOpenInApp: function () { post({ type: 'requestOpenInApp' }); },
            log: function (level, message) { post({ type: 'log', level: level, message: message }); }
          };
        })();
        """
        return WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }
}

// MARK: - Web -> Native

extension WebPreviewHost: WKScriptMessageHandler {

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == WebPreviewHost.messageName else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: message.body, options: []),
              let host = try? JSONDecoder().decode(HostMessage.self, from: data) else {
            return
        }
        route(host)
    }

    private func route(_ message: HostMessage) {
        switch message {
        case .ready(let schemaVersion):
            delegate?.webPreviewHostDidBecomeReady(self, schemaVersion: schemaVersion)
        case .rendered(let height, _, _):
            delegate?.webPreviewHost(self, didRenderHeight: height)
        case .error(let stage, let messageText):
            delegate?.webPreviewHost(self, didFailStage: stage, message: messageText)
        case .openURL(let urlString):
            if let url = Self.externalURLToOpen(urlString) {
                delegate?.webPreviewHost(self, didRequestOpen: url)
            } else {
                delegate?.webPreviewHost(self, didLog: "warn", message: "blocked external url: \(urlString)")
            }
        case .modeChanged(let view):
            delegate?.webPreviewHost(self, didChangeMode: view)
        case let .editApplied(editId, renderToken, documentRevision, startLine, endLine, text):
            // Forwarded verbatim; the DELEGATE owns validation (revision + bounds) before
            // any buffer mutation. Read-only hosts (appex) log and drop it.
            delegate?.webPreviewHost(self, didApplyEdit: AppliedEdit(
                editId: editId,
                renderToken: renderToken,
                documentRevision: documentRevision,
                startLine: startLine,
                endLine: endLine,
                text: text))
        case let .editBlockStarted(start, end):
            // Real delegate edges now (P0.7): the app window's webEditBusy tracker
            // hangs off these; read-only hosts inherit the protocol-extension no-ops.
            delegate?.webPreviewHost(self, didStartEditBlock: start, end: end)
        case .editBlockCancelled:
            delegate?.webPreviewHostDidCancelEditBlock(self)
        case .requestOpenInApp:
            delegate?.webPreviewHostDidRequestOpenInApp(self)
        case .log(let level, let messageText):
            delegate?.webPreviewHost(self, didLog: level.rawValue, message: messageText)
        }
    }

    /// Defense-in-depth allowlist (the JS shim also validates): only `http`/`https`/`mailto`,
    /// and an `http(s)` URL must carry a non-empty host — rejecting
    /// `http:///…`, `https:` with no authority, and other malformed forms.
    static func externalURLToOpen(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else { return nil }
        switch scheme {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return nil }
            return url
        case "mailto":
            return url
        default:
            return nil
        }
    }
}

// MARK: - Navigation hardening

extension WebPreviewHost: WKNavigationDelegate {

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        // Allow only in-bundle file loads (the initial preview.html + its local subresources),
        // matched on a COMPONENT BOUNDARY so a sibling like `…/web-other` can't slip past a bare
        // `hasPrefix`.
        if let url = navigationAction.request.url,
           url.isFileURL,
           Self.isInsideWebDirectory(url, webDirectory: webDirectoryURL) {
            decisionHandler(.allow)
            return
        }
        // External links open ONLY on an explicit user link activation —
        // never on redirects, form submits, or programmatic/`other` navigations. Everything else
        // is cancelled and logged.
        if navigationAction.navigationType == .linkActivated,
           let raw = navigationAction.request.url?.absoluteString,
           let url = Self.externalURLToOpen(raw) {
            delegate?.webPreviewHost(self, didRequestOpen: url)
        } else if let url = navigationAction.request.url {
            delegate?.webPreviewHost(self, didLog: "warn", message: "blocked navigation: \(url.absoluteString)")
        }
        decisionHandler(.cancel)
    }

    /// Component-boundary containment: a file URL is allowed only when it IS the bundle `web/`
    /// dir or lies strictly within it. Both paths are standardized + realpath'd, then matched on
    /// the `webPath + "/"` boundary (never a raw `hasPrefix`, which `…/web-other` would satisfy).
    static func isInsideWebDirectory(_ url: URL, webDirectory: URL) -> Bool {
        let webPath = webDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let candidate = url.standardizedFileURL.resolvingSymlinksInPath().path
        if candidate == webPath { return true }
        let prefix = webPath.hasSuffix("/") ? webPath : webPath + "/"
        return candidate.hasPrefix(prefix)
    }
}

extension WebPreviewHost: WKUIDelegate {

    // Deny new windows / popups outright.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        // A new-window request only arises from a user gesture; still validate the target
        // through the same allowlist (http(s) must carry a host) before routing it out.
        if let raw = navigationAction.request.url?.absoluteString,
           let url = Self.externalURLToOpen(raw) {
            delegate?.webPreviewHost(self, didRequestOpen: url)
        }
        return nil
    }
}

// MARK: - Weak message-handler proxy

/// Forwards `WKScriptMessage`s to a weakly-held delegate so the user content controller
/// doesn't retain the host (which would leak the webview for the appex's lifetime).
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var delegate: WKScriptMessageHandler?

    init(_ delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(controller, didReceive: message)
    }
}
