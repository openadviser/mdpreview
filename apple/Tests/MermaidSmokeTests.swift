import WebKit
import XCTest

final class MermaidSmokeTests: XCTestCase {
    @MainActor
    func testVendoredScriptRendersFlowchartOffline() async throws {
        let scriptURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/assets/mermaid.min.js")
        let script = try String(contentsOf: scriptURL, encoding: .utf8)
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        // The viewer loads Mermaid as a classic script, not an ES module.
        _ = try await webView.evaluateJavaScript(script + "\n;void 0")
        let rendered = try await webView.callAsyncJavaScript("""
            const node = document.createElement('pre');
            node.className = 'mermaid';
            node.textContent = 'flowchart LR\\n A[Input] --> B[Output]';
            document.body.append(node);
            mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: 'default' });
            await mermaid.run({ nodes: [node] });
            const svg = node.querySelector('svg');
            return !!svg && svg.textContent.includes('Input') && svg.textContent.includes('Output');
            """, arguments: [:], in: nil, contentWorld: .page)
        XCTAssertEqual(rendered as? Bool, true)
    }
}
