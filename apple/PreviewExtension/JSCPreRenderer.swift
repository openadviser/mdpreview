//
//  JSCPreRenderer.swift
//  PreviewExtension (mdpreview Quick Look appex)
//
//  Path B: runs the SAME `generator.bundle.js` headless in JavaScriptCore to produce the
//  full `RenderResult` off the WKWebView, so the webview loads only `viewer.bundle.js`
//  (never `renderer.bundle.js`) and just injects the pre-rendered object.
//
//  DISABLED IN v1 (see ROADMAP). Path B is gated OFF behind `isEnabled`
//  and is UNREFERENCED by `PreviewViewController`: a wall-clock watchdog cannot interrupt a hot
//  in-process `JSContext` (ReDoS / infinite loop), so a crafted doc would keep burning CPU in
//  the appex after the completion handler fires. Re-enabling Path B requires a KILLABLE helper
//  process (out-of-line JSC) — not the private `JSContextGroupSetExecutionTimeLimit`. The type
//  is kept in-tree so the renderer-parity work is preserved; `preRender` fails closed while off.
//
//  Bounding (R2-C), for when Path B is eventually re-enabled. Path B is NOT the safety fallback —
//  the plain-text NSAttributedString path is. It is bounded by:
//   - HARD INPUT CAPS applied BEFORE entering JSC (doc size / estimated node + image count);
//     over-cap docs never enter JSC;
//   - the caller runs `preRender` on a background queue under a wall-clock watchdog and
//     abandons the result on timeout (JSContext can't be interrupted from another thread).
//
//  TODO(JSC-timeout): a hard in-context CPU bound needs `JSContextGroupSetExecutionTimeLimit`,
//  which lives in the PRIVATE `JSContextRefPrivate.h` header and is not exposed to Swift via
//  the `JavaScriptCore` module — bridging it requires a vendored C shim. Until then the
//  bound is input-caps + the caller's watchdog (above). This keeps the project building while
//  the C-timeout spike is gated to a later milestone.
//

import Foundation
import JavaScriptCore

final class JSCPreRenderer {

    enum Failure: Error {
        /// Path B is disabled in v1 (roadmap); `preRender` refuses to run.
        case disabled
        /// `generator.bundle.js` was missing or unreadable.
        case bundleMissing
        /// Input exceeded a hard pre-JSC cap; the caller must not run Path B.
        case inputOverCap
        /// A JS exception was thrown while loading the bundle or rendering.
        case jsException(String)
        /// The render produced no usable JSON result.
        case badResult
    }

    /// Path B master switch. DISABLED in v1 — flip on only once a killable out-of-process JSC
    /// host exists. While `false`, `preRender` fails closed.
    static let isEnabled = false

    /// Hard caps applied BEFORE entering JSC.
    static let maxMarkdownBytes = 4 * 1024 * 1024
    /// A coarse node estimate (block-ish line count) above which we refuse Path B.
    static let maxEstimatedNodes = 60_000
    /// Image-reference estimate cap.
    static let maxImageRefs = 400

    private let generatorURL: URL

    init(generatorURL: URL) {
        self.generatorURL = generatorURL
    }

    /// Synchronously renders `request` headlessly. Run this on a background queue under a
    /// wall-clock watchdog; on timeout, abandon and use the plain-text fallback.
    ///
    /// `request.markdown` must be set and `request.preRendered` nil on entry (it is the input
    /// to the pure renderer); the returned `RenderResult` becomes the webview's `preRendered`.
    func preRender(_ request: RenderRequest) throws -> RenderResult {
        // Fail closed: Path B is roadmap and must never run unbounded in-process JS in v1.
        guard Self.isEnabled else { throw Failure.disabled }
        guard let markdown = request.markdown else { throw Failure.inputOverCap }
        try Self.enforceInputCaps(markdown: markdown)

        guard let source = try? String(contentsOf: generatorURL, encoding: .utf8) else {
            throw Failure.bundleMissing
        }

        // A fresh VM per render → fully isolated, torn down when this scope exits.
        let vm = JSVirtualMachine()
        guard let context = JSContext(virtualMachine: vm) else { throw Failure.bundleMissing }

        var pendingException: String?
        context.exceptionHandler = { _, value in
            pendingException = value?.toString() ?? "unknown JS exception"
        }

        context.evaluateScript(source, withSourceURL: generatorURL)
        if let pendingException { throw Failure.jsException(pendingException) }

        // Pass the request as a JSON string and parse it inside JSC, then stringify the result.
        let requestJSON = try encodeRequest(request)
        context.setObject(requestJSON, forKeyedSubscript: "__mdpreviewReq" as NSString)

        let script = """
        (function () {
          var api = globalThis.mdpreview;
          if (!api || typeof api.renderToHTML !== 'function') {
            throw new Error('generator bundle missing mdpreview.renderToHTML');
          }
          return JSON.stringify(api.renderToHTML(JSON.parse(__mdpreviewReq)));
        })()
        """
        let resultValue = context.evaluateScript(script)
        if let pendingException { throw Failure.jsException(pendingException) }

        guard let json = resultValue?.toString(),
              json != "undefined", json != "null",
              let data = json.data(using: .utf8) else {
            throw Failure.badResult
        }

        do {
            return try JSONDecoder().decode(RenderResult.self, from: data)
        } catch {
            throw Failure.badResult
        }
    }

    // MARK: - Caps + encoding

    /// Cheap, conservative structural estimate so pathological input never enters JSC.
    static func enforceInputCaps(markdown: String) throws {
        let bytes = markdown.utf8.count
        guard bytes <= maxMarkdownBytes else { throw Failure.inputOverCap }

        // Node estimate ≈ newline count (one block-ish node per line, upper-bounded).
        // Count newline SCALARS, not Characters: Swift graphemes fuse "\r\n" into ONE
        // Character that != "\n", so a CRLF document would count ZERO lines and sail
        // past this cap (kept in behavior-parity with
        // RichTextExportService.enforceInputCaps by a ContractTests fixture).
        let newlines = markdown.unicodeScalars.reduce(into: 0) { acc, scalar in
            if scalar == "\n" { acc += 1 }
        }
        guard newlines <= maxEstimatedNodes else { throw Failure.inputOverCap }

        // Image-ref estimate: occurrences of "![" (covers `![]()` and Obsidian `![[ ]]`).
        guard estimateImageRefs(markdown) <= maxImageRefs else { throw Failure.inputOverCap }
    }

    /// Counts `![` occurrences — an upper bound on embedded images, used only as a cap gate.
    static func estimateImageRefs(_ markdown: String) -> Int {
        var count = 0
        var previous: Character?
        for ch in markdown {
            if previous == "!" && ch == "[" { count += 1 }
            previous = ch
        }
        return count
    }

    private func encodeRequest(_ request: RenderRequest) throws -> String {
        let data = try JSONEncoder().encode(request)
        guard let json = String(data: data, encoding: .utf8) else { throw Failure.badResult }
        return json
    }
}
