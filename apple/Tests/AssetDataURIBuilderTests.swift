//
//  AssetDataURIBuilderTests.swift
//  mdpreview — Tests
//
//  Pins the M2b HTML-export image-inlining policy: `mdpreview-asset://` and local
//  refs become capped `data:` URIs under the SAME scope/normalization/allowlist as
//  the live AssetResolver; SVG is never inlined; the wrong token, scope escapes,
//  remote leftovers, oversized files and budget overruns all degrade to the styled
//  placeholder + one warning. The output never carries a non-`data:` image ref.
//

import XCTest

final class AssetDataURIBuilderTests: XCTestCase {

    private let token = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    private var scopeDir: URL!
    private var documentURL: URL!

    /// Smallest valid PNG magic + padding (the sniffer reads magic bytes only).
    private let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 0, count: 24)
    private let svgBytes = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>".utf8)

    override func setUpWithError() throws {
        scopeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-export-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scopeDir, withIntermediateDirectories: true)
        documentURL = scopeDir.appendingPathComponent("doc.md")
        try Data("# doc".utf8).write(to: documentURL)
        try pngBytes.write(to: scopeDir.appendingPathComponent("pic.png"))
        try svgBytes.write(to: scopeDir.appendingPathComponent("vector.svg"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scopeDir)
    }

    private func makeBuilder(
        maxImageBytes: Int = 2_000_000,
        maxTotalImageBytes: Int = 8_000_000
    ) -> AssetDataURIBuilder {
        AssetDataURIBuilder(
            documentURL: documentURL,
            renderToken: token,
            maxImageBytes: maxImageBytes,
            maxTotalImageBytes: maxTotalImageBytes)
    }

    private func img(_ src: String, alt: String? = nil) -> String {
        let altAttr = alt.map { " alt=\"\($0)\"" } ?? ""
        return "<img src=\"\(src)\"\(altAttr)>"
    }

    // MARK: - Inlining

    func testAssetURLBecomesDataURI() {
        let out = makeBuilder().inlineImages(in: img("mdpreview-asset://\(token)/pic.png"))
        XCTAssertTrue(out.html.contains("src=\"data:image/png;base64,"))
        XCTAssertFalse(out.html.contains("mdpreview-asset:"))
        XCTAssertEqual(out.warnings, [])
    }

    func testBareRelativeRefBecomesDataURI() {
        let out = makeBuilder().inlineImages(in: img("pic.png") + img("./pic.png"))
        XCTAssertEqual(out.html.components(separatedBy: "data:image/png;base64,").count - 1, 2)
        XCTAssertEqual(out.warnings, [])
    }

    /// A well-formed pre-existing raster data: URI (real PNG magic in the payload).
    private var pngDataURI: String { "data:image/png;base64,\(pngBytes.base64EncodedString())" }

    func testRasterDataURISrcPassesThroughUntouched() {
        let tag = img(pngDataURI)
        let out = makeBuilder().inlineImages(in: tag)
        XCTAssertEqual(out.html, tag)
        XCTAssertEqual(out.warnings, [])
    }

    func testOtherAttributesSurviveInlining() {
        let out = makeBuilder().inlineImages(
            in: "<img class=\"x\" src=\"pic.png\" alt=\"picture\" width=\"10\">")
        XCTAssertTrue(out.html.contains("class=\"x\""))
        XCTAssertTrue(out.html.contains("alt=\"picture\""))
        XCTAssertTrue(out.html.contains("width=\"10\""))
        XCTAssertTrue(out.html.contains("src=\"data:image/png;base64,"))
    }

    // MARK: - Degradations (placeholder + warning, never a live ref)

    private func assertPlaceholder(
        _ out: AssetDataURIBuilder.Output,
        warningContains fragment: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(out.html.contains("mdpreview-export-placeholder"), "no placeholder in \(out.html)",
                      file: file, line: line)
        XCTAssertFalse(out.html.contains("<img"), "img tag survived: \(out.html)", file: file, line: line)
        XCTAssertEqual(out.warnings.count, 1, file: file, line: line)
        XCTAssertTrue(out.warnings[0].contains(fragment), "warning \(out.warnings) missing \(fragment)",
                      file: file, line: line)
    }

    func testWrongRenderTokenIsRejected() {
        let out = makeBuilder().inlineImages(
            in: img("mdpreview-asset://other-token-0123456789abcdef/pic.png"))
        assertPlaceholder(out, warningContains: "render-token mismatch")
    }

    func testSVGIsNeverInlined() {
        let out = makeBuilder().inlineImages(in: img("vector.svg", alt: "diagram"))
        assertPlaceholder(out, warningContains: "SVG image not inlined")
        XCTAssertTrue(out.warnings[0].contains("diagram")) // placeholder named by alt
    }

    func testParentEscapeIsRejected() {
        let out = makeBuilder().inlineImages(in: img("../outside.png"))
        assertPlaceholder(out, warningContains: "parent-escape")
    }

    // MARK: - Obsidian vault: note-relative resolution (same rule as AssetResolver)

    /// `vault/.obsidian/` + `vault/notes/note.md`, plus `vault-outside/` next to the vault.
    private func makeVaultBuilder() throws -> (builder: AssetDataURIBuilder, vault: URL) {
        let vault = scopeDir.appendingPathComponent("vault", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vault.appendingPathComponent("notes/img"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vault.appendingPathComponent("assets"), withIntermediateDirectories: true)
        let note = vault.appendingPathComponent("notes/note.md")
        try Data("# note".utf8).write(to: note)
        return (AssetDataURIBuilder(documentURL: note, renderToken: token), vault)
    }

    private func dataURI(_ bytes: Data) -> String { "data:image/png;base64,\(bytes.base64EncodedString())" }

    func testVaultSubfolderNoteResolvesRelativeToNote() throws {
        let (builder, vault) = try makeVaultBuilder()
        let noteLocal = pngBytes + Data([1])
        try noteLocal.write(to: vault.appendingPathComponent("notes/img/a.png"))
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("img"), withIntermediateDirectories: true)
        try (pngBytes + Data([2])).write(to: vault.appendingPathComponent("img/a.png"))

        for src in ["img/a.png", "mdpreview-asset://\(token)/img%2Fa.png"] {
            let out = builder.inlineImages(in: img(src))
            XCTAssertTrue(out.html.contains(dataURI(noteLocal)), "\(src) must inline the note-relative file")
            XCTAssertEqual(out.warnings, [])
        }
    }

    func testVaultParentSiblingIsInlined() throws {
        let (builder, vault) = try makeVaultBuilder()
        try pngBytes.write(to: vault.appendingPathComponent("assets/a.png"))
        let out = builder.inlineImages(
            in: img("../assets/a.png") + img("mdpreview-asset://\(token)/..%2Fassets%2Fa.png"))
        XCTAssertEqual(out.html.components(separatedBy: dataURI(pngBytes)).count - 1, 2)
        XCTAssertEqual(out.warnings, [])
    }

    func testVaultRootRelativeFallback() throws {
        let (builder, vault) = try makeVaultBuilder()
        try pngBytes.write(to: vault.appendingPathComponent("assets/b.png"))
        let out = builder.inlineImages(in: img("assets/b.png"))
        XCTAssertTrue(out.html.contains(dataURI(pngBytes)))
        XCTAssertEqual(out.warnings, [])
    }

    func testVaultParentEscapeIsRejected() throws {
        let (builder, _) = try makeVaultBuilder()
        // `pic.png` sits in the test root, one level ABOVE the vault root.
        let out = builder.inlineImages(in: img("../../pic.png"))
        assertPlaceholder(out, warningContains: "parent-escape")
    }

    func testVaultSymlinkedDirectoryEscapeIsRejected() throws {
        let (builder, vault) = try makeVaultBuilder()
        try FileManager.default.createSymbolicLink(
            at: vault.appendingPathComponent("notes/link"), withDestinationURL: scopeDir)
        let out = builder.inlineImages(in: img("link/pic.png"))
        assertPlaceholder(out, warningContains: "escapes-scope")
    }

    // MARK: - Shared descriptor primitive (same open/read as the live resolver)

    /// A named pipe is refused promptly (non-blocking open + regular-file check) instead of
    /// hanging the export. Run off-main with a timeout so a regression fails rather than hangs.
    func testFIFOIsRejectedWithoutBlocking() throws {
        let fifo = scopeDir.appendingPathComponent("pipe.png")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let builder = makeBuilder()
        let done = expectation(description: "export returned")
        var out: AssetDataURIBuilder.Output?
        DispatchQueue.global().async {
            out = builder.inlineImages(in: self.img("pipe.png"))
            done.fulfill()
        }
        if XCTWaiter().wait(for: [done], timeout: 5) != .completed {
            // Unblock a reader stuck in open() so the worker thread can exit, then fail.
            let writer = open(fifo.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { close(writer) }
            return XCTFail("export blocked on a FIFO")
        }
        assertPlaceholder(try XCTUnwrap(out), warningContains: "not-a-file")
    }

    /// A symlink as the final path component is refused, exactly as the live preview's
    /// `O_NOFOLLOW` open refuses it — even when it points at an in-scope image.
    func testTerminalSymlinkIsRejected() throws {
        try FileManager.default.createSymbolicLink(
            at: scopeDir.appendingPathComponent("link.png"),
            withDestinationURL: scopeDir.appendingPathComponent("pic.png"))
        let out = makeBuilder().inlineImages(in: img("link.png"))
        assertPlaceholder(out, warningContains: "unreadable")
        XCTAssertFalse(out.html.contains("data:image"))
    }

    /// A permission-denied note-relative file is final: export must NOT fall back to the
    /// same-named vault-root file (only a missing note-relative file falls back).
    func testPermissionDeniedNoteRelativeFileDoesNotFallBackToVaultRoot() throws {
        let (builder, vault) = try makeVaultBuilder()
        let noteLocal = vault.appendingPathComponent("notes/img/a.png")
        try (pngBytes + Data([1])).write(to: noteLocal)
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("img"), withIntermediateDirectories: true)
        let vaultRoot = pngBytes + Data([2])
        try vaultRoot.write(to: vault.appendingPathComponent("img/a.png"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: noteLocal.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: noteLocal.path)
        }

        let out = builder.inlineImages(in: img("img/a.png"))
        assertPlaceholder(out, warningContains: "unreadable")
        XCTAssertFalse(out.html.contains(dataURI(vaultRoot)), "the vault-root file must not be inlined")
    }

    /// A source larger than the per-image cap is rejected without being inlined (the fd
    /// preflight; a file that grows after it is caught by the bounded read — see
    /// `AssetResolverTests.testBoundedReadRejectsFileGrownPastCapAfterOpen`).
    func testSourceLargerThanCapIsRejected() throws {
        try (pngBytes + Data(repeating: 0x41, count: 4096))
            .write(to: scopeDir.appendingPathComponent("big.png"))
        let out = makeBuilder(maxImageBytes: 1024).inlineImages(in: img("big.png"))
        assertPlaceholder(out, warningContains: "size limit")
    }

    func testAbsolutePathIsRejected() {
        let out = makeBuilder().inlineImages(in: img("mdpreview-asset://\(token)/%2Fetc/passwd"))
        assertPlaceholder(out, warningContains: "rejected")
    }

    func testRemoteLeftoverIsDegraded() {
        let out = makeBuilder().inlineImages(in: img("https://cdn.example/x.png"))
        assertPlaceholder(out, warningContains: "not exported")
    }

    func testMissingFileIsDegraded() {
        let out = makeBuilder().inlineImages(in: img("nope.png"))
        assertPlaceholder(out, warningContains: "image not found")
    }

    func testPerImageCapIsEnforced() {
        let out = makeBuilder(maxImageBytes: 16).inlineImages(in: img("pic.png"))
        assertPlaceholder(out, warningContains: "size limit")
    }

    func testTotalBudgetIsEnforcedAcrossImages() {
        // Each inlined URI is ~60 bytes; a 70-byte total budget admits one, not two.
        let out = makeBuilder(maxTotalImageBytes: 70)
            .inlineImages(in: img("pic.png") + img("pic.png"))
        XCTAssertEqual(out.html.components(separatedBy: "data:image/png;base64,").count - 1, 1)
        XCTAssertEqual(out.warnings.count, 1)
        XCTAssertTrue(out.warnings[0].contains("budget"))
    }

    func testNonImageBytesAreRejectedBySniffer() throws {
        try Data("just text".utf8).write(to: scopeDir.appendingPathComponent("fake.png"))
        let out = makeBuilder().inlineImages(in: img("fake.png"))
        assertPlaceholder(out, warningContains: "type not allowed")
    }

    /// The invariant the HTML pipeline asserts before writing: after this pass no
    /// non-`data:` image reference survives, whatever the input mix was.
    func testOutputNeverCarriesNonDataImageRef() {
        let mixed = img("pic.png")
            + img("mdpreview-asset://\(token)/pic.png")
            + img("https://cdn.example/a.png")
            + img("vector.svg")
            + img(pngDataURI)
        let out = makeBuilder().inlineImages(in: mixed)
        for match in ["https://", "mdpreview-asset:", "vector.svg"] {
            XCTAssertFalse(out.html.contains("src=\"\(match)"), "live ref survived: \(match)")
        }
        XCTAssertNil(HTMLExportService.invariantViolation(
            in: "<meta http-equiv=\"Content-Security-Policy\" content=\"x\">" + out.html))
    }

    // MARK: - Pre-existing data: URI gate

    func testSVGDataURIIsRejectedInAnyEncoding() {
        let svgB64 = svgBytes.base64EncodedString()
        for src in [
            "data:image/svg+xml,%3Csvg%3E%3C/svg%3E",           // plain, percent-encoded body
            "data:image/svg+xml;base64,\(svgB64)",              // base64
            "data:IMAGE/SVG+XML;charset=utf-8;base64,\(svgB64)", // casing + params
        ] {
            let out = makeBuilder().inlineImages(in: img(src, alt: "diagram"))
            assertPlaceholder(out, warningContains: "SVG image not inlined")
        }
    }

    func testNonRasterDataURIMIMEIsRejected() {
        let out = makeBuilder().inlineImages(
            in: img("data:text/html;base64,PGh0bWw+PC9odG1sPg=="))
        assertPlaceholder(out, warningContains: "type not allowed")
    }

    func testDataURIWithRasterLabelButNonRasterPayloadIsRejected() {
        // Declared PNG, payload is HTML — the sniffed bytes decide, never the label.
        let htmlB64 = Data("<html><body>x</body></html>".utf8).base64EncodedString()
        let out = makeBuilder().inlineImages(in: img("data:image/png;base64,\(htmlB64)"))
        assertPlaceholder(out, warningContains: "type not allowed")
    }

    func testDataURIWithSVGPayloadBehindRasterLabelIsRejected() {
        let out = makeBuilder().inlineImages(
            in: img("data:image/png;base64,\(svgBytes.base64EncodedString())"))
        assertPlaceholder(out, warningContains: "SVG image not inlined")
    }

    func testNonBase64RasterDataURIIsRejected() {
        let out = makeBuilder().inlineImages(in: img("data:image/png,rawbytes"))
        assertPlaceholder(out, warningContains: "type not allowed")
    }

    func testDataURICountsAgainstPerImageCap() {
        let out = makeBuilder(maxImageBytes: 16).inlineImages(in: img(pngDataURI))
        assertPlaceholder(out, warningContains: "size limit")
    }

    func testDataURICountsAgainstTotalBudget() {
        // Each URI is ~66 bytes; a 70-byte budget admits the first, not the second.
        let out = makeBuilder(maxTotalImageBytes: 70)
            .inlineImages(in: img(pngDataURI) + img(pngDataURI))
        XCTAssertEqual(out.html.components(separatedBy: "data:image/png;base64,").count - 1, 1)
        XCTAssertEqual(out.warnings.count, 1)
        XCTAssertTrue(out.warnings[0].contains("budget"))
    }

    func testDataURIAndInlinedImagesShareOneBudget() {
        // A passthrough data: URI consumes budget the local inline then can't have.
        let uriBytes = pngDataURI.utf8.count
        let out = makeBuilder(maxTotalImageBytes: uriBytes + 10)
            .inlineImages(in: img(pngDataURI) + img("pic.png"))
        XCTAssertEqual(out.warnings.count, 1)
        XCTAssertTrue(out.warnings[0].contains("budget"))
    }

    // MARK: - srcset stripping

    func testSrcsetIsStrippedFromInlinedImages() {
        let out = makeBuilder().inlineImages(
            in: "<img src=\"pic.png\" srcset=\"https://evil.example/x.png 2x\" alt=\"a\">")
        XCTAssertTrue(out.html.contains("src=\"data:image/png;base64,"))
        XCTAssertFalse(out.html.lowercased().contains("srcset"))
        XCTAssertTrue(out.html.contains("alt=\"a\""))
    }

    func testSrcsetIsStrippedFromDataURIPassthrough() {
        let out = makeBuilder().inlineImages(
            in: "<img srcset=\"https://evil.example/x.png 2x\" src=\"\(pngDataURI)\">")
        XCTAssertFalse(out.html.lowercased().contains("srcset"))
        XCTAssertTrue(out.html.contains("src=\"data:image/png;base64,"))
        XCTAssertEqual(out.warnings, [])
    }

    // MARK: - Final invariant gate extensions

    private let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"x\">"

    func testInvariantRejectsSurvivingSrcset() {
        XCTAssertNotNil(HTMLExportService.invariantViolation(
            in: csp + "<img src=\"\(pngDataURI)\" srcset=\"https://evil 2x\">"))
    }

    func testInvariantRejectsNonRasterDataImage() {
        XCTAssertNotNil(HTMLExportService.invariantViolation(
            in: csp + "<img src=\"data:image/svg+xml;base64,\(svgBytes.base64EncodedString())\">"))
        XCTAssertNotNil(HTMLExportService.invariantViolation(
            in: csp + "<img src=\"data:text/html;base64,AAAA\">"))
    }

    func testInvariantRejectsOversizedDataImage() {
        let big = "data:image/png;base64,\(pngBytes.base64EncodedString())"
            + String(repeating: "A", count: AssetDataURIBuilder.defaultMaxImageBytes)
        XCTAssertNotNil(HTMLExportService.invariantViolation(in: csp + "<img src=\"\(big)\">"))
    }

    func testInvariantRejectsNonDataImageSrc() {
        XCTAssertNotNil(HTMLExportService.invariantViolation(
            in: csp + "<img src=\"https://cdn.example/x.png\">"))
        XCTAssertNotNil(HTMLExportService.invariantViolation(in: csp + "<img alt=\"no src\">"))
    }

    func testInvariantAcceptsCompliantRasterDataImage() {
        XCTAssertNil(HTMLExportService.invariantViolation(
            in: csp + "<img src=\"\(pngDataURI)\" alt=\"ok\">"))
    }

    // MARK: - Pure helpers

    func testEntityDecodingRoundTripsRendererEscapes() {
        XCTAssertEqual(AssetDataURIBuilder.decodeEntities("a&amp;b &lt;x&gt; &quot;q&quot;"),
                       "a&b <x> \"q\"")
    }

    func testInvariantViolationDetectsScriptAndAssetRefs() {
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"x\">"
        XCTAssertNotNil(HTMLExportService.invariantViolation(in: csp + "<script>x</script>"))
        XCTAssertNotNil(HTMLExportService.invariantViolation(in: csp + "<img src=\"mdpreview-asset://t/x\">"))
        XCTAssertNotNil(HTMLExportService.invariantViolation(in: "<p>no csp</p>"))
        XCTAssertNil(HTMLExportService.invariantViolation(in: csp + "<p>fine</p>"))
    }

    // MARK: - Frozen live-preview scope (export never re-discovers the vault)

    /// `scopeDir/notes/note.md` with `scopeDir/assets/a.png`; the scope is frozen (as the live
    /// window resolver does), THEN a `.obsidian` marker appears at `scopeDir`.
    private func makeLateVault() throws -> (note: URL, frozen: AssetResolver.Scope) {
        let fm = FileManager.default
        try fm.createDirectory(at: scopeDir.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try fm.createDirectory(at: scopeDir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        let note = scopeDir.appendingPathComponent("notes/note.md")
        try Data("# note".utf8).write(to: note)
        try pngBytes.write(to: scopeDir.appendingPathComponent("assets/a.png"))
        let frozen = AssetResolver(documentURL: note, renderToken: token).frozenScope
        try fm.createDirectory(at: scopeDir.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        return (note, frozen)
    }

    /// With the live resolver's frozen scope, a vault marker created after freezing does NOT
    /// widen export: the vault-sibling image the preview refuses is a placeholder, not inlined.
    /// (Re-discovering from the document URL — the no-live-resolver fallback — would widen it.)
    func testFrozenScopeIgnoresVaultMarkerCreatedAfterFreeze() throws {
        let (note, frozen) = try makeLateVault()
        let html = img("../assets/a.png") + img("mdpreview-asset://\(token)/..%2Fassets%2Fa.png")

        let out = AssetDataURIBuilder(scope: frozen, renderToken: token).inlineImages(in: html)
        XCTAssertFalse(out.html.contains("data:image/png"), "export must not embed what the preview refuses")
        XCTAssertEqual(out.warnings.count, 2)
        XCTAssertTrue(out.warnings.allSatisfy { $0.contains("parent-escape") }, "\(out.warnings)")

        // Contrast: discovery at export time sees the late marker (why export must not use it).
        let rediscovered = AssetDataURIBuilder(documentURL: note, renderToken: token).inlineImages(in: html)
        XCTAssertEqual(rediscovered.warnings, [])
    }

    /// The same guarantee end-to-end through HTML export stage 2 (inlining + invariants + write):
    /// a request carrying the frozen scope writes a placeholder, never the late-vault image.
    func testHTMLExportUsesFrozenScopeIgnoringLateVaultMarker() throws {
        let (note, frozen) = try makeLateVault()
        let destination = scopeDir.appendingPathComponent("out.html")
        let assembled = "<!doctype html><meta http-equiv=\"Content-Security-Policy\" content=\"x\">"
            + img("mdpreview-asset://\(token)/..%2Fassets%2Fa.png", alt: "late")
        let request = HTMLExportService.Request(
            webDirectoryURL: scopeDir, documentURL: note, renderToken: token, title: "t",
            themeId: "default", customCss: "", destination: destination, assetScope: frozen)

        let done = expectation(description: "export stage 2 completed")
        var result: Result<[String], Error>?
        HTMLExportService.finishOffMain(
            assembledHTML: assembled, assemblyWarnings: [], request: request
        ) { result = $0; done.fulfill() }
        wait(for: [done], timeout: 10)

        let warnings = try XCTUnwrap(result).get()
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings[0].contains("parent-escape"), "\(warnings)")
        let written = try String(contentsOf: destination, encoding: .utf8)
        XCTAssertTrue(written.contains("mdpreview-export-placeholder"))
        XCTAssertFalse(written.contains("data:image/png"))
    }
}
