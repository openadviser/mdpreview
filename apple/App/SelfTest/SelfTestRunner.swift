//
//  SelfTestRunner.swift
//  mdpreview — Companion app
//
//  The post-install reliability self-test (FR-17 / IMPL §12). Runs, in order:
//    1. Extension registered      — `pluginkit -mAvvv` contains our appex bundle id.
//    2. Extension enabled         — the pluginkit status flag for our id is `+`.
//    3. UTI conflicts (best-effort) — enumerate other Quick Look preview extensions and
//       surface them as guidance. NEVER asserts which extension actually served a file.
//    4. Bundle integrity          — manifest version + sha256 of every shipped asset.
//    5. Live render (offline)      — render a sample .md (math + Mermaid + image) end-to-end
//       in an embedded WKWebView using the same bundle; assert it posts `rendered`, no error.
//    5b. No-network defense        — install the SAME production no-network `WKContentRuleList`
//       and inject a remote `<img>`/`<script>` aimed at a loopback egress monitor; assert ZERO
//       network connections, proving render completes with no egress.
//    6. macOS version note         — recorded for future-OS breakage reports.
//
//  Produces a copy-pasteable diagnostic block. This target is NOT sandboxed, so `Process`
//  (pluginkit) is available.
//

import Foundation
import Network
import WebKit
import UniformTypeIdentifiers

// MARK: - Report model

enum SelfTestStatus {
    case pass
    case warn
    case fail
    case info
}

struct SelfTestCheck: Identifiable {
    let id = UUID()
    let title: String
    let status: SelfTestStatus
    let detail: String
    let remediation: String?

    init(_ title: String, _ status: SelfTestStatus, _ detail: String, remediation: String? = nil) {
        self.title = title
        self.status = status
        self.detail = detail
        self.remediation = remediation
    }
}

struct SelfTestReport {
    let generatedAt: Date
    let osVersion: String
    let appVersion: String
    let appBuild: String
    let bundleSummary: String
    let checks: [SelfTestCheck]
    /// Other QL preview extensions whose `QLSupportedContentTypes` actually claim a
    /// Markdown UTI — the real nondeterministic-winner risk.
    let markdownCompetitors: [String]
    /// Other QL preview extensions that claim broad supertypes such as `public.text`
    /// or `public.data`; Markdown conforms to these, so Finder may still pick them.
    let broadTextCompetitors: [String]
    /// Other (non-Apple) QL preview extensions that do NOT claim Markdown — context only.
    let otherExtensions: [String]

    var overall: SelfTestStatus {
        if checks.contains(where: { $0.status == .fail }) { return .fail }
        if checks.contains(where: { $0.status == .warn }) { return .warn }
        return .pass
    }

    /// One-click bug report: turns "it silently broke on the new macOS" into a paste.
    var diagnosticBlock: String {
        var lines: [String] = []
        lines.append("MD Preview self-test")
        lines.append("generated: \(ISO8601DateFormatter().string(from: generatedAt))")
        lines.append("app:       \(appVersion) (\(appBuild))")
        lines.append("macOS:     \(osVersion)")
        lines.append("bundle:    \(bundleSummary)")
        lines.append("overall:   \(overall.token)")
        lines.append("")
        for check in checks {
            lines.append("[\(check.status.token)] \(check.title) — \(check.detail)")
            if let remediation = check.remediation {
                lines.append("      ↳ \(remediation)")
            }
        }
        if !markdownCompetitors.isEmpty {
            lines.append("")
            lines.append("other Quick Look extensions that CLAIM Markdown (may win the race):")
            for id in markdownCompetitors { lines.append("  • \(id)") }
        }
        if !broadTextCompetitors.isEmpty {
            lines.append("")
            lines.append("broad text/data Quick Look extensions (can also match Markdown):")
            for id in broadTextCompetitors { lines.append("  • \(id)") }
        }
        if !otherExtensions.isEmpty {
            lines.append("")
            lines.append("other Quick Look preview extensions (do not claim Markdown):")
            for id in otherExtensions { lines.append("  • \(id)") }
        }
        return lines.joined(separator: "\n")
    }
}

extension SelfTestStatus {
    var token: String {
        switch self {
        case .pass: return "PASS"
        case .warn: return "WARN"
        case .fail: return "FAIL"
        case .info: return "INFO"
        }
    }
}

// MARK: - Extension enumeration

struct ExtensionState {
    var pluginkitAvailable: Bool
    var registered: Bool
    var enabled: Bool
    /// Non-Apple QL preview extensions whose Info.plist `QLSupportedContentTypes`
    /// advertise a Markdown UTI — the genuine conflict set.
    var markdownCompetitors: [String]
    /// Non-Apple QL preview extensions whose content types are Markdown supertypes
    /// (`public.plain-text`, `public.text`, `public.data`, etc.).
    var broadTextCompetitors: [String]
    /// All other non-Apple QL preview extensions (not Markdown claimants).
    var otherExtensions: [String]

    /// The genuine conflict set surfaced in onboarding — only extensions that actually
    /// claim a Markdown UTI, so we no longer flag unrelated previewers.
    var competitors: [String] { markdownCompetitors + broadTextCompetitors }
}

// MARK: - Runner

@MainActor
final class SelfTestRunner: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var report: SelfTestReport?

    /// Our appex bundle id — matches `project.yml` / the embedded PreviewExtension.
    static let appexBundleID = "com.openadviser.mdpreview.PreviewExtension"

    // MARK: Full run

    func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        var checks: [SelfTestCheck] = []

        // 1 + 2 + 3 — registration / enablement / competitors.
        let state = await Self.enumerateExtensions()
        if !state.pluginkitAvailable {
            checks.append(SelfTestCheck(
                "Extension registered", .warn,
                "Could not run pluginkit to verify registration.",
                remediation: "Open the app once from /Applications, then re-run."))
        } else if state.registered {
            checks.append(SelfTestCheck(
                "Extension registered", .pass,
                "\(Self.appexBundleID) is known to the system."))
        } else {
            checks.append(SelfTestCheck(
                "Extension registered", .fail,
                "The Quick Look extension is not registered with macOS.",
                remediation: "Move MD Preview.app to /Applications and launch it once to register the extension."))
        }

        if state.registered {
            if state.enabled {
                checks.append(SelfTestCheck(
                    "Extension enabled", .pass,
                    "Enabled in \(QuickLookSettingsLocation.pane) › Quick Look."))
            } else {
                checks.append(SelfTestCheck(
                    "Extension enabled", .warn,
                    "Registered but not enabled.",
                    remediation: "Enable it under \(QuickLookSettingsLocation.fullPath)."))
            }
        }

        if !state.markdownCompetitors.isEmpty {
            let list = state.markdownCompetitors.joined(separator: ", ")
            checks.append(SelfTestCheck(
                "Markdown UTI conflicts", .warn,
                "Other Quick Look extensions also claim Markdown: \(list).",
                remediation: "These compete for `.md` previews and the winner is nondeterministic — if Markdown shows as plain text, try disabling them in \(QuickLookSettingsLocation.fullPath). (MD Preview cannot confirm which extension served a given file.)"))
        } else if !state.broadTextCompetitors.isEmpty {
            let list = state.broadTextCompetitors.joined(separator: ", ")
            checks.append(SelfTestCheck(
                "Markdown UTI conflicts", .warn,
                "Other Quick Look extensions claim broad text/data UTIs that Markdown conforms to: \(list).",
                remediation: "These can still win Finder previews for `.md` files; disable them in \(QuickLookSettingsLocation.fullPath) if Finder does not show MD Preview."))
        } else if !state.otherExtensions.isEmpty {
            checks.append(SelfTestCheck(
                "Markdown UTI conflicts", .pass,
                "No other Quick Look extension claims Markdown (\(state.otherExtensions.count) unrelated preview extension(s) installed)."))
        } else {
            checks.append(SelfTestCheck(
                "Markdown UTI conflicts", .pass,
                "No other Quick Look preview extensions detected."))
        }

        // App Group settings sync — if the container is missing, the appex falls back
        // to built-in defaults regardless of what the app shows.
        if AppGroup.containerURL == nil {
            checks.append(SelfTestCheck(
                "Settings sync (App Group)", .warn,
                "The shared App Group container is unavailable — the Quick Look extension uses built-in defaults instead of your saved settings.",
                remediation: "Reinstall MD Preview; if it persists, the app may be missing its App Group entitlement."))
        } else {
            checks.append(SelfTestCheck(
                "Settings sync (App Group)", .pass,
                "Shared settings container is reachable; your preferences reach the Quick Look extension."))
        }

        // 4 — bundle integrity.
        let (integrity, bundleSummary) = Self.checkBundleIntegrity()
        checks.append(integrity)

        // 5 — live render, offline.
        let probe = LiveRenderProbe(request: Self.sampleRequest())
        let renderOutcome = await probe.run()
        switch renderOutcome {
        case .rendered(let durationMs):
            checks.append(SelfTestCheck(
                "Live render (offline)", .pass,
                "Sample rendered in \(Int(durationMs)) ms (math + Mermaid + image), no errors."))
        case .failed(let message):
            checks.append(SelfTestCheck(
                "Live render (offline)", .fail,
                "The bundle reported an error: \(message).",
                remediation: "Reinstall MD Preview — the web bundle may be stale or corrupt."))
        case .timeout:
            checks.append(SelfTestCheck(
                "Live render (offline)", .fail,
                "Render timed out before posting `rendered`.",
                remediation: "Reinstall MD Preview — the web bundle may be stale or corrupt."))
        case .bundleMissing:
            checks.append(SelfTestCheck(
                "Live render (offline)", .fail,
                "Could not locate the shared web bundle.",
                remediation: "Reinstall MD Preview from the signed .dmg."))
        }

        // 5b — no-network defense-in-depth: the probe installed the SAME production
        // content-rule list and aimed a remote <img>/<script> at a loopback egress monitor.
        if case .bundleMissing = renderOutcome {
            // No bundle → the no-network probe never ran; the failure above already covers it.
        } else {
            checks.append(Self.noNetworkCheck(probe))
        }

        // 6 — OS note (always informational).
        checks.append(SelfTestCheck(
            "macOS version", .info,
            ProcessInfo.processInfo.operatingSystemVersionString))

        report = SelfTestReport(
            generatedAt: Date(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            appVersion: AppInfo.shortVersion,
            appBuild: AppInfo.build,
            bundleSummary: bundleSummary,
            checks: checks,
            markdownCompetitors: state.markdownCompetitors,
            broadTextCompetitors: state.broadTextCompetitors,
            otherExtensions: state.otherExtensions)
    }

    /// Lightweight registration/enable probe for the onboarding "are we enabled?" badge.
    func enablementState() async -> ExtensionState {
        await Self.enumerateExtensions()
    }

    // MARK: Bundle integrity

    private static func checkBundleIntegrity() -> (SelfTestCheck, String) {
        let locator = BundleLocator.resolved()
        guard locator.hasWebBundle, let manifest = locator.loadManifest() else {
            return (SelfTestCheck(
                "Bundle integrity", .fail,
                "web/manifest.json is missing or unreadable.",
                remediation: "Reinstall MD Preview — the bundle did not copy correctly."),
                "missing")
        }

        var hash = "—"
        if let url = locator.manifestURL, let data = try? Data(contentsOf: url) {
            hash = String(BundleLocator.sha256Hex(data).prefix(12))
        }
        let summary = "\(manifest.name) \(manifest.version) [\(hash)]"

        let problems = locator.integrityProblems()
        if manifest.version != AppInfo.shortVersion {
            return (SelfTestCheck(
                "Bundle integrity", .fail,
                "Bundle version \(manifest.version) differs from app version \(AppInfo.shortVersion).",
                remediation: "Reinstall MD Preview — the embedded renderer is from a different release."),
                summary)
        } else if problems.isEmpty {
            let detail = "manifest \(manifest.version), \(manifest.assets.count) assets verified."
            return (SelfTestCheck("Bundle integrity", .pass, detail), summary)
        } else {
            let list = problems.prefix(6).joined(separator: ", ")
            return (SelfTestCheck(
                "Bundle integrity", .fail,
                "\(problems.count) asset(s) missing or hash-mismatched: \(list).",
                remediation: "Reinstall MD Preview — the bundle is stale or partial."),
                summary)
        }
    }

    // MARK: pluginkit enumeration

    /// One parsed `pluginkit -vvv` plugin block: its enable flag (if any) + bundle path.
    private struct PluginEntry {
        var flag: Character?
        var path: String?
    }

    private static func enumerateExtensions() async -> ExtensionState {
        guard let output = await pluginkitOutput() else {
            return ExtensionState(
                pluginkitAvailable: false, registered: false, enabled: false,
                markdownCompetitors: [], broadTextCompetitors: [], otherExtensions: [])
        }

        let plugins = parsePlugins(output)
        let mine = plugins[appexBundleID]
        let registered = mine != nil
        let enabled = mine?.flag == "+"

        // Classify each non-Apple competitor by whether its Info.plist actually claims
        // a Markdown UTI — so we stop warning about unrelated previewers.
        var markdownCompetitors: [String] = []
        var broadTextCompetitors: [String] = []
        var otherExtensions: [String] = []
        for (id, entry) in plugins where id != appexBundleID && !id.hasPrefix("com.apple.") {
            guard entry.flag == "+" else { continue }
            if let path = entry.path {
                switch pluginMarkdownClaim(appexPath: path) {
                case .exact:
                    markdownCompetitors.append(id)
                case .broadText:
                    broadTextCompetitors.append(id)
                case .none:
                    otherExtensions.append(id)
                }
            } else {
                otherExtensions.append(id)
            }
        }

        return ExtensionState(
            pluginkitAvailable: true,
            registered: registered,
            enabled: enabled,
            markdownCompetitors: markdownCompetitors.sorted(),
            broadTextCompetitors: broadTextCompetitors.sorted(),
            otherExtensions: otherExtensions.sorted())
    }

    /// Parses `pluginkit -mAvvv` output into `bundleID -> (flag, path)`. A header line is
    /// `[flag] id(version)` (no ` = `); the following indented `Path = …` line gives the
    /// appex bundle path used to read its declared content types.
    private static func parsePlugins(_ output: String) -> [String: PluginEntry] {
        var result: [String: PluginEntry] = [:]
        var currentID: String?
        let header = try? NSRegularExpression(
            pattern: "^\\s*([+\\-!?])?\\s*([A-Za-z0-9_][A-Za-z0-9_.-]+)\\(([^()]*)\\)\\s*$")

        output.enumerateLines { line, _ in
            let ns = line as NSString
            if !line.contains(" = "),
               let header,
               let match = header.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                let id = ns.substring(with: match.range(at: 2))
                var flag: Character?
                let flagRange = match.range(at: 1)
                if flagRange.location != NSNotFound {
                    flag = ns.substring(with: flagRange).first
                }
                currentID = id
                if result[id] == nil {
                    result[id] = PluginEntry(flag: flag, path: nil)
                } else if let flag, result[id]?.flag == nil {
                    result[id]?.flag = flag
                }
                return
            }
            // Detail line — capture the bundle Path for the current plugin.
            if let currentID, let marker = line.range(of: "Path = ") {
                let value = line[marker.upperBound...].trimmingCharacters(in: .whitespaces)
                if !value.isEmpty, result[currentID]?.path == nil {
                    result[currentID]?.path = value
                }
            }
        }
        return result
    }

    private enum MarkdownClaim {
        case none
        case exact
        case broadText
    }

    /// Classifies whether the appex at `appexPath` can serve Markdown through
    /// `QLSupportedContentTypes`: directly, or through broad supertypes.
    private static func pluginMarkdownClaim(appexPath: String) -> MarkdownClaim {
        let infoURL = URL(fileURLWithPath: appexPath)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        guard
            let data = try? Data(contentsOf: infoURL),
            let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let info = object as? [String: Any],
            let ext = info["NSExtension"] as? [String: Any],
            let attrs = ext["NSExtensionAttributes"] as? [String: Any],
            let types = attrs["QLSupportedContentTypes"] as? [String]
        else {
            return .none
        }
        let markdownIDs = Set(MarkdownUTI.supportedUTIs)
        let broadTextIDs = Set(["public.plain-text", "public.text", "public.data", "public.content", "public.item"])
        var sawBroadText = false
        for identifier in types {
            if markdownIDs.contains(identifier) { return .exact }
            if identifier.range(of: "markdown", options: .caseInsensitive) != nil { return .exact }
            if let type = UTType(identifier), UTType.isMarkdown(type) { return .exact }
            if broadTextIDs.contains(identifier) { sawBroadText = true }
        }
        return sawBroadText ? .broadText : .none
    }

    /// Thread-safe holder for the stdout bytes drained on a background queue.
    private final class DataBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Data()
        func set(_ data: Data) { lock.lock(); value = data; lock.unlock() }
        func get() -> Data { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// Runs `pluginkit -mAvvv -p com.apple.quicklook.preview` off the main thread,
    /// draining stdout concurrently, discarding stderr, and enforcing a hard timeout so
    /// a hung/chatty pluginkit can never deadlock or stall the self-test.
    private static func pluginkitOutput(timeout: TimeInterval = 8) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            process.arguments = ["-mAvvv", "-p", "com.apple.quicklook.preview"]
            let outPipe = Pipe()
            process.standardOutput = outPipe
            // Discard stderr: an undrained stderr pipe deadlocks once its 64 KB buffer
            // fills (pluginkit -vvv is chatty) and we never read it.
            process.standardError = FileHandle.nullDevice

            let outHandle = outPipe.fileHandleForReading
            let box = DataBox()
            let drained = DispatchSemaphore(value: 0)
            // Drain stdout concurrently so a full pipe buffer can't wedge the child.
            // `readDataToEndOfFile` returns at EOF (normal exit OR our termination).
            DispatchQueue.global(qos: .userInitiated).async {
                box.set(outHandle.readDataToEndOfFile())
                drained.signal()
            }

            do {
                try process.run()
            } catch {
                // Close the parent's write end so the drainer observes EOF, then reap it.
                try? outPipe.fileHandleForWriting.close()
                drained.wait()
                return nil
            }

            // Hard timeout: terminate, then SIGKILL, a hung pluginkit.
            if drained.wait(timeout: .now() + timeout) == .timedOut {
                process.terminate()
                if drained.wait(timeout: .now() + 1) == .timedOut {
                    kill(process.processIdentifier, SIGKILL)
                    _ = drained.wait(timeout: .now() + 2)
                }
                process.waitUntilExit()
                return nil
            }
            process.waitUntilExit()
            return String(data: box.get(), encoding: .utf8)
        }.value
    }

    // MARK: Sample render request

    /// Sample doc exercising math, Mermaid, and an image (IMPL §12.5). The image is a
    /// self-contained 1×1 `data:` PNG — no scheme handler is registered in this probe
    /// webview, so an inline data URI is what actually renders (CSP allows `img-src
    /// data:`), keeping the "image" claim honest (N3).
    private static let sampleMarkdown = """
    # MD Preview self-test

    **Bold**, `code`, and a [link](https://example.com).

    - list item one
    - list item two

    | a | b |
    | - | - |
    | 1 | 2 |

    Inline math $E = mc^2$ and a block:

    $$\\int_0^1 x^2\\,dx = \\tfrac{1}{3}$$

    ```mermaid
    flowchart LR
      A[Start] --> B{OK?}
      B -->|yes| C[Done]
    ```

    ![sample image](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==)
    """

    static func sampleRequest() -> RenderRequest {
        // Shared factory: one assembly path (and a LOWERCASED token — an uppercase
        // `UUID().uuidString` fails the JS validator and renders plaintext).
        RenderRequestFactory.request(
            markdown: sampleMarkdown,
            settings: .defaults,
            appearance: .light)
    }

    // MARK: No-network defense

    /// Reports the no-network defense-in-depth result after the live-render probe: whether the
    /// SAME production `WKContentRuleList` compiled+installed, and whether the injected remote
    /// `<img>`/`<script>` reached the loopback egress monitor (it must not).
    private static func noNetworkCheck(_ probe: LiveRenderProbe) -> SelfTestCheck {
        let ruleNote = probe.ruleListInstalled
            ? "block-network content-rule list installed"
            : "content-rule list failed to compile — relying on the page CSP alone"

        // A real escape is always a hard failure. A loopback hit can only occur after the remote
        // fixture was injected into a live page while the monitor was up, so a non-zero count is
        // unambiguous.
        if probe.egressHits > 0 {
            return SelfTestCheck(
                "No-network defense", .fail,
                "A remote subresource escaped to the network: \(probe.egressHits) connection(s) reached the loopback egress probe.",
                remediation: "Report this with diagnostics — the no-network content-rule list and the page CSP failed to block remote resources.")
        }

        // `egressHits == 0` only PROVES zero egress when the whole observation ran: the loopback
        // monitor started, the remote <img>/<script> fixture was injected into a live page, and
        // the post-render grace elapsed so a regressed connection had time to land. Without all
        // three, zero egress proves nothing → never PASS on timeout / monitor-unavailable.
        let observed = probe.monitorStarted && probe.egressFixtureInjected && probe.graceElapsed
        guard observed else {
            // The render reached the fixture-injection point but the observation never completed
            // (a render failure/timeout cut the post-render grace short): we planted a remote
            // resource and could not confirm it was blocked → FAIL, not a silent skip.
            if probe.egressFixtureInjected {
                return SelfTestCheck(
                    "No-network defense", .fail,
                    "Could not confirm zero egress: the remote fixture was injected but the render did not complete cleanly, so the egress observation never finished (\(ruleNote)).",
                    remediation: "Re-run the self-test; if the live render also fails, reinstall MD Preview.")
            }
            // The egress probe never ran — either the render never reached the fixture-injection
            // point (`ready`) or the loopback monitor could not start. Skip rather than PASS; any
            // render failure is already explained by the live-render check above.
            let reason = probe.monitorStarted
                ? "the render never reached the point where the remote fixture loads"
                : "the loopback egress monitor could not start"
            return SelfTestCheck(
                "No-network defense", .warn,
                "Skipped: \(reason), so zero egress could not be independently observed (\(ruleNote)).",
                remediation: "Re-run the self-test to exercise the no-network defense.")
        }

        // The full observation ran and recorded zero egress.
        if probe.ruleListInstalled {
            return SelfTestCheck(
                "No-network defense", .pass,
                "Remote <img>/<script> fixture blocked: 0 network connections (\(ruleNote)).")
        }

        return SelfTestCheck(
            "No-network defense", .warn,
            "Remote <img>/<script> fixture blocked: 0 network connections, but the \(ruleNote).",
            remediation: "Reinstall MD Preview; if this persists, the WebKit content-rule list store is unavailable on this system.")
    }
}

// MARK: - Headless live-render probe

/// Loads `preview.html` in an offscreen WKWebView, renders the request, and resolves once
/// the bundle posts `rendered` / `error` — or a timeout fires. Network is never used: the
/// page CSP forbids it AND we install the SAME production no-network `WKContentRuleList`.
/// This is a renderer smoke test PLUS the zero-egress proof, NOT a Quick Look assertion.
@MainActor
final class LiveRenderProbe: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    enum Outcome {
        case rendered(durationMs: Double)
        case failed(String)
        case timeout
        case bundleMissing
    }

    /// No-network defense telemetry, readable after `run()` regardless of outcome.
    /// `egressHits == 0` only PROVES zero egress when the whole observation ran: the loopback
    /// monitor started, the remote fixture was injected into a live page, and the post-render
    /// grace elapsed. PASS therefore requires all of these, never `egressHits == 0` alone.
    private(set) var ruleListInstalled = false
    private(set) var monitorStarted = false
    private(set) var egressFixtureInjected = false
    private(set) var graceElapsed = false
    private(set) var egressHits = 0

    /// MUST stay in parity with `WebPreviewHost.noNetworkRuleListJSON` / `…Identifier` so the
    /// self-test installs the SAME production rule list it claims to exercise. Sharing the
    /// identifier lets WebKit's rule-list store reuse the cached compiled list.
    private static let noNetworkRuleListIdentifier = "mdpreview-block-network-v1"
    private static let noNetworkRuleListJSON = """
    [
      { "trigger": { "url-filter": "^https?://" }, "action": { "type": "block" } }
    ]
    """

    private let request: RenderRequest
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var finished = false
    private var timeoutTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?
    private var egressMonitor: NetworkEgressMonitor?

    init(request: RenderRequest) {
        self.request = request
        super.init()
    }

    func run(timeout: TimeInterval = 12) async -> Outcome {
        let locator = BundleLocator.resolved()
        guard
            locator.hasWebBundle,
            let html = locator.previewHTMLURL,
            let dir = locator.webDirectoryURL
        else {
            return .bundleMissing
        }

        // Start a loopback-only listener (best-effort) so a remote subresource that escaped the
        // defenses would surface as a REAL connection — the observable zero-egress proof.
        egressMonitor = await NetworkEgressMonitor.start()
        monitorStarted = egressMonitor != nil

        // Compile + install the SAME production no-network rule list (defense-in-depth). On
        // failure we still render (CSP stays primary) and the self-test FLAGS the degraded
        // defense — it never silently fails open.
        let ruleList = await Self.compileNoNetworkRuleList()
        ruleListInstalled = ruleList != nil

        return await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
            self.continuation = continuation

            let config = WKWebViewConfiguration()
            let contentController = WKUserContentController()
            contentController.add(self, name: "mdHost")
            if let ruleList { contentController.add(ruleList) }
            config.userContentController = contentController

            let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
            webView.navigationDelegate = self
            self.webView = webView

            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.finish(.timeout)
            }

            webView.loadFileURL(html, allowingReadAccessTo: dir)
        }
    }

    /// Compiles the production no-network rule list (WebKit caches by identifier). Returns
    /// `nil` on store-unavailable / compile failure so the caller can flag the degraded defense.
    private static func compileNoNetworkRuleList() async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<WKContentRuleList?, Never>) in
            store.compileContentRuleList(
                forIdentifier: noNetworkRuleListIdentifier,
                encodedContentRuleList: noNetworkRuleListJSON
            ) { ruleList, error in
                if let error {
                    NSLog("[mdpreview] self-test no-network rule list compile failed: %@", error.localizedDescription)
                }
                continuation.resume(returning: ruleList)
            }
        }
    }

    /// Injects a remote `<img>` + `<script>` aimed at the loopback egress monitor. With the rule
    /// list and CSP in force these loads are blocked and never open a connection; if a defense
    /// regressed the monitor would record the egress. `port` is a trusted integer — no external
    /// input is interpolated into the script body.
    private func injectEgressFixture(into webView: WKWebView, port: UInt16) {
        let origin = "http://127.0.0.1:\(port)"
        // The IIFE RETURNS `true` only when the remote <img>/<script> were actually appended, so the
        // completion handler can confirm the fixture really ran in a live page.
        let js = """
        (function () {
          try {
            var bust = Date.now().toString(36);
            var img = new Image();
            img.src = '\(origin)/egress-probe.png?b=' + bust;
            document.body.appendChild(img);
            var s = document.createElement('script');
            s.src = '\(origin)/egress-probe.js?b=' + bust;
            document.body.appendChild(s);
            return true;
          } catch (e) {
            return false;
          }
        })();
        """
        webView.evaluateJavaScript(js) { [weak self] result, error in
            // Mark the fixture injected ONLY once the JS ran without error AND reported success —
            // never merely because `evaluateJavaScript` was called — so a later `egressHits == 0` is
            // a meaningful zero-egress observation rather than a false pass.
            guard let self, error == nil, (result as? Bool) == true else { return }
            self.egressFixtureInjected = true
        }
    }

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard
            let dict = message.body as? [String: Any],
            let type = dict["type"] as? String
        else { return }

        switch type {
        case "ready":
            if let webView {
                // Plant the remote-egress fixture BEFORE rendering so any (blocked) load is
                // attempted while the page is live, then drive the actual render. `egressFixtureInjected`
                // is set inside the injection's completion handler — only once the JS actually ran —
                // so a later `egressHits == 0` is a meaningful zero-egress observation.
                if let monitor = egressMonitor {
                    injectEgressFixture(into: webView, port: monitor.port)
                }
                WebRender.send(request, to: webView)
            }
        case "rendered":
            let duration = (dict["durationMs"] as? NSNumber)?.doubleValue ?? 0
            // Grace so a loopback connection (only on a defense regression) has time to land
            // before we sample the egress count.
            finishAfterEgressGrace(.rendered(durationMs: duration))
        case "error":
            let stage = dict["stage"] as? String ?? "?"
            let message = dict["message"] as? String ?? "?"
            finish(.failed("\(stage): \(message)"))
        default:
            break
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .other,
           navigationAction.request.url?.isFileURL == true {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    private func finishAfterEgressGrace(_ outcome: Outcome) {
        guard !finished else { return }
        graceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            // A timeout/error may have finished the probe during the grace sleep; don't overwrite
            // that outcome with a clean "no egress observed" one, and don't mark the grace elapsed
            // for it. `graceElapsed` is set ONLY immediately before finishing the rendered
            // outcome, so it can never make a failed run look like a clean zero-egress observation.
            guard !self.finished else { return }
            self.graceElapsed = true
            self.finish(outcome)
        }
    }

    private func finish(_ outcome: Outcome) {
        guard !finished else { return }
        finished = true
        graceTask?.cancel()
        graceTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        egressHits = egressMonitor?.hitCount ?? 0
        egressMonitor?.stop()
        egressMonitor = nil
        webView?.configuration.userContentController.removeAllScriptMessageHandlers()
        webView?.navigationDelegate = nil
        webView = nil
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}

// MARK: - Loopback egress monitor (zero-egress proof)

/// A loopback-only TCP listener that records any inbound connection. The live-render probe
/// points a remote `<img>`/`<script>` at `http://127.0.0.1:<port>/…`; with the no-network
/// content-rule list and the page CSP in force, ZERO connections arrive — observable proof of
/// zero network egress. Bound to the loopback interface only, so it never leaves the host.
private final class NetworkEgressMonitor: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener
    private let counter: HitCounter

    fileprivate init(listener: NWListener, port: UInt16, counter: HitCounter) {
        self.listener = listener
        self.port = port
        self.counter = counter
    }

    var hitCount: Int { counter.count }

    func stop() { listener.cancel() }

    /// Binds an OS-assigned loopback port and starts accepting connections. Returns `nil` if a
    /// loopback listener cannot be created or does not become ready promptly; the probe then
    /// renders without an independent egress observation (reported as such).
    static func start(readyTimeout: TimeInterval = 2) async -> NetworkEgressMonitor? {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback        // 127.0.0.1 only — never leaves the host
        params.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: params) else { return nil }

        // Count connections via a holder set up BEFORE start, so no early connection is missed.
        let counter = HitCounter()
        listener.newConnectionHandler = { connection in
            counter.increment()
            connection.cancel()
        }

        let queue = DispatchQueue(label: "com.openadviser.mdpreview.egress-monitor")
        let resolver = PortResolver()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: resolver.resolve(listener.port?.rawValue)
            case .failed, .cancelled: resolver.resolve(nil)
            default: break
            }
        }

        let port: UInt16? = await withCheckedContinuation { continuation in
            resolver.attach(continuation)
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + readyTimeout) { resolver.resolve(nil) }
        }

        guard let port else { listener.cancel(); return nil }
        return NetworkEgressMonitor(listener: listener, port: port, counter: counter)
    }
}

/// Thread-safe inbound-connection tally.
private final class HitCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
}

/// One-shot resolver guarding the listener `ready` / timeout double-fire race so the
/// `withCheckedContinuation` resumes exactly once.
private final class PortResolver: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<UInt16?, Never>?
    private var resolved = false
    private var resolvedValue: UInt16?

    func attach(_ continuation: CheckedContinuation<UInt16?, Never>) {
        lock.lock()
        if resolved {
            let value = resolvedValue
            lock.unlock()
            continuation.resume(returning: value)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func resolve(_ value: UInt16?) {
        lock.lock()
        guard !resolved else { lock.unlock(); return }
        resolved = true
        resolvedValue = value
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
