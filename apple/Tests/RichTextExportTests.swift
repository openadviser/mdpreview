//
//  RichTextExportTests.swift
//  mdpreview — Tests
//
//  M2b DOCX/ODT pipeline: (1) the pre-import validator IS the enforceable
//  zero-egress boundary — every fetchable non-`data:` reference and every hard cap
//  is rejected BEFORE `NSAttributedString(html:)` can see a byte; (2) the app-side
//  JSC runner renders the rich-text profile from the real `generator.bundle.js`
//  under the SAME input caps as the appex's JSCPreRenderer; (3) a conversion smoke
//  test proves tiny profile HTML becomes non-empty docx/odt (zip magic).
//

import XCTest
import AppKit

final class RichTextExportTests: XCTestCase {

    // MARK: - Validator: egress rejection (blocking gate 5)

    private func violations(_ html: String) -> [String] {
        RichTextImportValidator.violations(in: html)
    }

    // Real sniffable payloads (the validator DECODES and sniffs every
    // data: image payload — a dummy base64 body no longer passes).
    private static let pngBase64 =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII="
    private static let jpegBase64 = "/9j/4AAQSkZJRgAB"
    private static let gifBase64 = "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
    private static let svgBase64 =
        "PHN2ZyB4bWxucz0naHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmcnPjxzY3JpcHQ+YWxlcnQoMSk8L3NjcmlwdD48L3N2Zz4="

    func testCleanProfileHTMLPasses() {
        let html = """
        <h1>Hi</h1><p><code class="tex">$x^2$</code></p>
        <p><img src="data:image/png;base64,\(Self.pngBase64)" alt="ok"></p>
        <p><a href="https://example.com/page">a link is a reference, not a fetch</a></p>
        <pre><code>&lt;div style=&quot;background:url(http://x)&quot;&gt; escaped sample</code></pre>
        <pre><code>plain url(http://in-code-text) survives too</code></pre>
        """
        XCTAssertEqual(violations(html), [])
    }

    func testNonDataSrcIsRejected() {
        XCTAssertFalse(violations("<img src=\"https://evil.example/x.png\">").isEmpty)
        XCTAssertFalse(violations("<img src=\"file:///etc/passwd\">").isEmpty)
        XCTAssertFalse(violations("<img src=\"mdpreview-asset://tok/x.png\">").isEmpty)
        XCTAssertFalse(violations("<img src=\"sibling.png\">").isEmpty)
    }

    func testForbiddenElementsAreRejected() {
        for html in [
            "<script>x()</script>",
            "<style>.x{background:url(https://evil)}</style>",
            "<link rel=\"stylesheet\" href=\"https://evil\">",
            "<iframe src=\"https://evil\"></iframe>",
            "<object data=\"https://evil\"></object>",
            "<video src=\"https://evil\"></video>",
            "<meta http-equiv=\"refresh\" content=\"0;url=https://evil\">",
        ] {
            XCTAssertFalse(violations(html).isEmpty, "accepted: \(html)")
        }
    }

    func testStyleAttributeEgressIsRejected() {
        XCTAssertFalse(violations("<p style=\"background:url(https://evil/x)\">x</p>").isEmpty)
        XCTAssertFalse(violations("<p style=\"@import 'https://evil'\">x</p>").isEmpty)
    }

    func testSrcsetIsRejected() {
        XCTAssertFalse(violations("<img src=\"data:image/png;base64,AA\" srcset=\"https://evil 2x\">").isEmpty)
    }

    // MARK: - Validator: src attribute forms + data: MIME gate

    func testSingleQuotedAndUnquotedNonDataSrcAreRejected() {
        // The WebKit legacy importer parses all three quoting forms — so must we.
        XCTAssertFalse(violations("<img src='https://evil.example/x.png'>").isEmpty)
        XCTAssertFalse(violations("<img src=https://evil.example/x.png>").isEmpty)
        XCTAssertFalse(violations("<img src='sibling.png'>").isEmpty)
        XCTAssertFalse(violations("<img src=file:///etc/passwd>").isEmpty)
    }

    func testSVGDataImageIsRejectedInAnyEncodingAndQuoting() {
        XCTAssertFalse(violations("<img src=\"data:image/svg+xml;base64,AAAA\">").isEmpty)
        XCTAssertFalse(violations("<img src='data:image/svg+xml,%3Csvg%3E'>").isEmpty)
        XCTAssertFalse(violations("<img src=data:image/svg+xml;base64,AAAA>").isEmpty)
        XCTAssertFalse(violations("<img src=\"data:IMAGE/SVG+XML;charset=utf-8,x\">").isEmpty)
    }

    func testNonRasterDataMIMEIsRejected() {
        XCTAssertFalse(violations("<img src=\"data:text/html;base64,AAAA\">").isEmpty)
        XCTAssertFalse(violations("<img src=\"data:application/octet-stream;base64,AAAA\">").isEmpty)
        XCTAssertFalse(violations("<img src=\"data:,plain\">").isEmpty)   // no mediatype
    }

    func testRasterDataMIMEsPassTheGate() {
        XCTAssertEqual(violations("<img src=\"data:image/png;base64,\(Self.pngBase64)\">"), [])
        XCTAssertEqual(violations("<img src=\"data:image/jpeg;base64,\(Self.jpegBase64)\">"), [])
    }

    // MARK: - Validator: payload sniff gate

    func testDisguisedSVGDeclaredAsPNGIsRejected() {
        // The P1 regression: SVG bytes behind a raster-declared, base64 data: URI.
        // The declared gate alone trusted the mediatype; the sniff gate decodes
        // the payload prefix and sees `<svg` (via AssetResolver.sniffImageMIME).
        let disguised = "<img src=\"data:image/png;base64,\(Self.svgBase64)\">"
        let found = violations(disguised)
        XCTAssertFalse(found.isEmpty, "disguised SVG passed the importer boundary")
        XCTAssertTrue(found.contains { $0.contains("sniff gate") }, "unexpected reasons: \(found)")
    }

    func testLegitimatePNGPayloadStillPasses() {
        XCTAssertEqual(violations("<img src=\"data:image/png;base64,\(Self.pngBase64)\">"), [])
    }

    func testDeclaredVsSniffedRasterMismatchIsRejected() {
        // GIF bytes declared image/png: both types are allowlisted, but a payload
        // that lies about its type is rejected outright.
        let mismatched = "<img src=\"data:image/png;base64,\(Self.gifBase64)\">"
        let found = violations(mismatched)
        XCTAssertFalse(found.isEmpty, "declared-vs-sniffed mismatch passed the boundary")
        XCTAssertTrue(
            found.contains { $0.contains("declared image/png") && $0.contains("image/gif") },
            "unexpected reasons: \(found)")
    }

    func testNonBase64RasterDataURIIsRejected() {
        // A percent-encoded (non-base64) body is how SVG/HTML smuggle through —
        // base64 is REQUIRED even under a raster-declared mediatype.
        XCTAssertFalse(violations("<img src=\"data:image/png,rawbody\">").isEmpty)
    }

    func testUndecodableBase64PayloadIsRejected() {
        // Declared raster + base64 marker but garbage/too-short payload: the sniff
        // gate must reject rather than wave it through unverified.
        XCTAssertFalse(violations("<img src=\"data:image/png;base64,AA\">").isEmpty)
        XCTAssertFalse(violations("<img src=\"data:image/png;base64,####\">").isEmpty)
    }

    func testSrcsetIsRejectedInAnyQuotingForm() {
        XCTAssertFalse(violations("<img src=\"data:image/png;base64,AA\" srcset='https://evil 2x'>").isEmpty)
        XCTAssertFalse(violations("<img src=\"data:image/png;base64,AA\" srcset=https://evil>").isEmpty)
    }

    func testEscapedCodeTextWithSrcEqualsDoesNotFalseReject() {
        // Renderer text escapes `"` to &quot; — an escaped sample like
        // `src=&quot;http://x&quot;` must never trip the unquoted-src branch.
        XCTAssertEqual(violations(
            "<pre><code>&lt;img src=&quot;http://example.com/x.png&quot;&gt;</code></pre>"), [])
    }

    func testInlinedByteCountingCoversAllQuotingForms() {
        var caps = RichTextImportValidator.Caps()
        caps.maxInlinedImageBytes = 32
        let long = String(repeating: "A", count: 64)
        XCTAssertFalse(RichTextImportValidator.violations(
            in: "<img src='data:image/png;base64,\(long)'>", caps: caps).isEmpty)
    }

    // MARK: - Validator: hard pre-import caps

    func testHTMLByteCapIsEnforced() {
        var caps = RichTextImportValidator.Caps()
        caps.maxHTMLBytes = 64
        let html = "<p>" + String(repeating: "a", count: 128) + "</p>"
        XCTAssertFalse(RichTextImportValidator.violations(in: html, caps: caps).isEmpty)
    }

    func testElementCountCapIsEnforced() {
        var caps = RichTextImportValidator.Caps()
        caps.maxElementCount = 3
        let html = String(repeating: "<p>x</p>", count: 4)
        XCTAssertFalse(RichTextImportValidator.violations(in: html, caps: caps).isEmpty)
        // Escaped angle brackets in text never count as elements.
        XCTAssertEqual(RichTextImportValidator.violations(
            in: "<p>&lt;a&gt;&lt;b&gt;&lt;c&gt;&lt;d&gt;</p>", caps: caps), [])
    }

    func testAttachmentCountCapIsEnforced() {
        var caps = RichTextImportValidator.Caps()
        caps.maxAttachmentCount = 1
        let img = "<img src=\"data:image/png;base64,\(Self.pngBase64)\">"
        XCTAssertFalse(RichTextImportValidator.violations(in: img + img, caps: caps).isEmpty)
        XCTAssertEqual(RichTextImportValidator.violations(in: img, caps: caps), [])
    }

    func testInlinedImageByteCapIsEnforced() {
        var caps = RichTextImportValidator.Caps()
        caps.maxInlinedImageBytes = 32
        let big = "<img src=\"data:image/png;base64,\(String(repeating: "A", count: 64))\">"
        XCTAssertFalse(RichTextImportValidator.violations(in: big, caps: caps).isEmpty)
    }

    // MARK: - JSC input caps (parity with JSCPreRenderer)

    func testInputCapsMirrorJSCPreRenderer() {
        // The cap CONSTANTS must never drift between the app-side rich-text runner
        // and the appex pre-renderer (compiled into ContractTests for parity).
        XCTAssertEqual(RichTextExportService.maxMarkdownBytes, JSCPreRenderer.maxMarkdownBytes)
        XCTAssertEqual(RichTextExportService.maxEstimatedNodes, JSCPreRenderer.maxEstimatedNodes)
        XCTAssertEqual(RichTextExportService.maxImageRefs, JSCPreRenderer.maxImageRefs)
        XCTAssertEqual(RichTextExportService.maxMarkdownBytes, 4 * 1024 * 1024)
        XCTAssertEqual(RichTextExportService.maxEstimatedNodes, 60_000)
        XCTAssertEqual(RichTextExportService.maxImageRefs, 400)
    }

    func testOverCapMarkdownNeverEntersJSC() {
        let oversized = String(repeating: "a", count: RichTextExportService.maxMarkdownBytes + 1)
        XCTAssertThrowsError(try RichTextExportService.enforceInputCaps(markdown: oversized)) {
            XCTAssertEqual($0 as? RichTextExportService.Failure, .inputOverCap)
        }
        let tooManyLines = String(repeating: "\n", count: RichTextExportService.maxEstimatedNodes + 1)
        XCTAssertThrowsError(try RichTextExportService.enforceInputCaps(markdown: tooManyLines))
        let tooManyImages = String(repeating: "![](x.png) ", count: RichTextExportService.maxImageRefs + 1)
        XCTAssertThrowsError(try RichTextExportService.enforceInputCaps(markdown: tooManyImages))
        XCTAssertNoThrow(try RichTextExportService.enforceInputCaps(markdown: "# fine"))
    }

    /// BEHAVIOR parity: both cap enforcers accept/reject the SAME
    /// inputs — including CRLF documents, where a Character-based count fused
    /// "\r\n" into one grapheme and counted ZERO newlines.
    func testInputCapBehaviorParityWithJSCPreRendererIncludingCRLF() {
        let overNodeCap = RichTextExportService.maxEstimatedNodes + 1
        let fixtures: [(name: String, markdown: String, accepted: Bool)] = [
            ("small LF doc", "# hi\nline\n", true),
            ("small CRLF doc", "# hi\r\nline\r\n", true),
            ("LF doc over the node cap",
             String(repeating: "\n", count: overNodeCap), false),
            ("CRLF doc over the node cap (the CRLF miscount)",
             String(repeating: "\r\n", count: overNodeCap), false),
            ("CRLF doc just under the node cap",
             String(repeating: "\r\n", count: RichTextExportService.maxEstimatedNodes), true),
            ("byte-cap overflow",
             String(repeating: "a", count: RichTextExportService.maxMarkdownBytes + 1), false),
            ("image-ref overflow",
             String(repeating: "![](x) ", count: RichTextExportService.maxImageRefs + 1), false),
        ]
        for fixture in fixtures {
            let richAccepts = (try? RichTextExportService.enforceInputCaps(
                markdown: fixture.markdown)) != nil
            let jscAccepts = (try? JSCPreRenderer.enforceInputCaps(
                markdown: fixture.markdown)) != nil
            XCTAssertEqual(richAccepts, fixture.accepted,
                           "RichTextExportService verdict drifted for: \(fixture.name)")
            XCTAssertEqual(jscAccepts, fixture.accepted,
                           "JSCPreRenderer verdict drifted for: \(fixture.name)")
            XCTAssertEqual(richAccepts, jscAccepts,
                           "cap enforcers disagree on: \(fixture.name)")
        }
    }

    // MARK: - JSC profile render against the real generator bundle

    /// `apple/Tests/…` → repo `shared/dist/web/generator.bundle.js` (built by
    /// `npm run build`; skipped when the web bundle has not been built).
    private func generatorURL() throws -> URL {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // Tests/
            .deletingLastPathComponent()   // apple/
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("shared/dist/web/generator.bundle.js")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: url.path),
            "shared/dist/web not built — run `cd shared && npm run build` first")
        return url
    }

    func testProfileRenderProducesConservativeValidatableHTML() throws {
        let service = RichTextExportService(generatorURL: try generatorURL())
        let result = try service.renderProfileHTML(markdown: """
        # Title

        Inline math $x^2$ and a diagram:

        ```mermaid
        graph TD; A-->B
        ```

        ![remote](https://evil.example/x.png)
        """)
        XCTAssertTrue(result.html.contains("<h1>Title</h1>"))
        // Math → original TeX in monospace, never KaTeX markup.
        XCTAssertTrue(result.html.contains("$x^2$"))
        XCTAssertFalse(result.html.contains("class=\"katex"))
        // Mermaid → labeled source block.
        XCTAssertTrue(result.html.contains("Mermaid diagram (source)"))
        // Remote image degraded by the profile itself, with a warning.
        XCTAssertFalse(result.html.contains("https://evil.example"))
        XCTAssertFalse(result.warnings.isEmpty)
        // The profile output passes the importer boundary validator (zero egress).
        XCTAssertEqual(RichTextImportValidator.violations(in: result.html), [])
    }

    // MARK: - Conversion smoke (main-thread importer boundary)

    func testTinyDocumentConvertsToDocxAndOdtZipContainers() throws {
        let html = "<h1>Hello</h1><p>Tiny <strong>doc</strong>.</p>"
        for format in [RichTextExportService.RichTextFormat.docx, .odt] {
            let data: Data
            do {
                data = try RichTextExportService.convert(profileHTML: html, to: format)
            } catch {
                // The AppKit HTML importer needs WebKit plumbing that some headless
                // runners lack — skip (with the manual-QA line in TESTING.md) rather
                // than fail the suite on environment limitations.
                throw XCTSkip("NSAttributedString(html:) unavailable headless: \(error)")
            }
            XCTAssertGreaterThan(data.count, 0)
            // Both containers are zip archives: PK\x03\x04 magic.
            XCTAssertEqual([UInt8](data.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        }
    }

    func testConvertRefusesHostileHTMLBeforeTheImporter() {
        XCTAssertThrowsError(try RichTextExportService.convert(
            profileHTML: "<img src=\"https://evil.example/x.png\">", to: .docx)) { error in
            guard case RichTextExportService.Failure.importRejected(let list)? =
                error as? RichTextExportService.Failure else {
                return XCTFail("expected importRejected, got \(error)")
            }
            XCTAssertFalse(list.isEmpty)
        }
    }
}
