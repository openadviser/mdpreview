//
//  RenderRequestFactoryTests.swift
//  mdpreview — Tests
//
//  The factory is the ONE request-assembly path for app + appex. The load-bearing
//  assertion: its render token matches the JS validator's locked pattern — the v1
//  app used uppercase `UUID().uuidString`, failed `/^[a-z0-9-]{16,128}$/`, and the
//  Live Preview silently fell back to plaintext.
//

import XCTest

final class RenderRequestFactoryTests: XCTestCase {

    /// Mirrors RENDER_TOKEN_RE in viewer-entry.ts / assets/refs.ts.
    private let tokenPattern = "^[a-z0-9-]{16,128}$"

    private func matchesTokenPattern(_ token: String) -> Bool {
        token.range(of: tokenPattern, options: .regularExpression) != nil
    }

    func testMakeRenderTokenMatchesContractPattern() {
        for _ in 0..<100 {
            let token = RenderRequestFactory.makeRenderToken()
            XCTAssertTrue(
                matchesTokenPattern(token),
                "token \(token) must match \(tokenPattern) — uppercase fails the JS validator")
        }
    }

    func testUppercaseUUIDWouldFailThePattern() {
        // The regression this factory exists to prevent.
        XCTAssertFalse(matchesTokenPattern(UUID().uuidString))
    }

    // MARK: Shared token-shape validator (also gates editApplied.editId)

    func testIsValidTokenShapeAcceptsFactoryTokens() {
        for _ in 0..<20 {
            XCTAssertTrue(RenderRequestFactory.isValidTokenShape(
                RenderRequestFactory.makeRenderToken()))
        }
    }

    func testIsValidTokenShapeAcceptsViewerMintedEditIds() {
        // blockedit.ts mints `edit-` + 32 lowercase hex chars (37 total).
        XCTAssertTrue(RenderRequestFactory.isValidTokenShape(
            "edit-0123456789abcdef0123456789abcdef"))
    }

    func testIsValidTokenShapeRejectsBadShapes() {
        XCTAssertFalse(RenderRequestFactory.isValidTokenShape(""))
        XCTAssertFalse(RenderRequestFactory.isValidTokenShape("short-token"))         // 11 < 16
        XCTAssertFalse(RenderRequestFactory.isValidTokenShape(UUID().uuidString))     // uppercase
        XCTAssertFalse(RenderRequestFactory.isValidTokenShape(
            String(repeating: "a", count: 129)))                                      // too long
        XCTAssertFalse(RenderRequestFactory.isValidTokenShape(
            "edit_0123456789abcdef0123456789abcd"))                                   // underscore
        // ICU's `$` tolerates a trailing newline; the \A…\z spelling must not.
        XCTAssertFalse(RenderRequestFactory.isValidTokenShape(
            "0123456789abcdef\n"))
        XCTAssertTrue(RenderRequestFactory.isValidTokenShape(
            String(repeating: "a", count: 16)))                                       // boundary
        XCTAssertTrue(RenderRequestFactory.isValidTokenShape(
            String(repeating: "a", count: 128)))                                      // boundary
    }

    func testAppConvenienceRequestTokenAndShape() {
        let request = RenderRequestFactory.request(
            markdown: "# hi", settings: .defaults, appearance: .light)

        XCTAssertTrue(matchesTokenPattern(request.renderToken))
        XCTAssertEqual(request.schemaVersion, BridgeContract.schemaVersion)
        XCTAssertEqual(request.view, ViewState(interaction: .reading, surface: .rendered))
        XCTAssertEqual(
            request.capabilities,
            HostCapabilities(editing: false, export: false, webToolbar: false))
        XCTAssertEqual(request.documentRevision, 0)
        XCTAssertEqual(request.markdown, "# hi")
        XCTAssertNil(request.preRendered)
        // The app convenience path never truncates — defaults to false.
        XCTAssertFalse(request.inputTruncated)
        XCTAssertEqual(request.mermaidTheme, "default")
        XCTAssertTrue(request.assetMap.isEmpty)
    }

    func testAppConvenienceDarkAppearanceSelectsDarkMermaidTheme() {
        let request = RenderRequestFactory.request(
            markdown: "x", settings: .defaults, appearance: .dark)
        XCTAssertEqual(request.mermaidTheme, "dark")
        XCTAssertEqual(request.appearance, .dark)
    }

    func testFullRequestCarriesExplicitViewCapabilitiesAndRevision() {
        let request = RenderRequestFactory.request(
            markdown: "# doc",
            view: ViewState(interaction: .editing, surface: .source),
            capabilities: HostCapabilities(editing: true, export: true, webToolbar: false),
            documentRevision: 7,
            appearance: .light,
            flavorProfile: Settings.defaults.flavorProfile,
            theme: Settings.defaults.themeSpec,
            settings: Settings.defaults.renderSettings,
            mermaidTheme: "default")

        XCTAssertEqual(request.view, ViewState(interaction: .editing, surface: .source))
        XCTAssertEqual(request.capabilities, HostCapabilities(editing: true, export: true, webToolbar: false))
        XCTAssertEqual(request.documentRevision, 7)
        // Truncation defaults to false when the caller does not pass it (app paths).
        XCTAssertFalse(request.inputTruncated)
        XCTAssertTrue(matchesTokenPattern(request.renderToken))
    }

    func testFullRequestCarriesTheHostTruncationSignal() {
        // The appex passes doc.truncated from DocumentLoader; the factory must relay it.
        let request = RenderRequestFactory.request(
            markdown: "# truncated doc",
            inputTruncated: true,
            view: ViewState(interaction: .reading, surface: .rendered),
            capabilities: HostCapabilities(editing: false, export: false, webToolbar: true),
            appearance: .light,
            flavorProfile: Settings.defaults.flavorProfile,
            theme: Settings.defaults.themeSpec,
            settings: Settings.defaults.renderSettings,
            mermaidTheme: "default")
        XCTAssertTrue(request.inputTruncated)
    }

    func testDocumentRequestGrantsEditingAndExportButNoWebToolbar() {
        // The app document window: native chrome drives the modes, so the web
        // toolbar is capability-suppressed while editing + export are granted.
        let view = ViewState(interaction: .editing, surface: .rendered)
        let request = RenderRequestFactory.documentRequest(
            markdown: "# doc",
            settings: .defaults,
            view: view,
            documentRevision: 12,
            appearance: .dark,
            editingEnabled: true,
            renderToken: "doc-session-token-01")

        XCTAssertEqual(
            request.capabilities,
            HostCapabilities(editing: true, export: true, webToolbar: false))
        XCTAssertEqual(request.view, view)
        XCTAssertEqual(request.documentRevision, 12)
        XCTAssertEqual(request.markdown, "# doc")
        XCTAssertEqual(request.schemaVersion, BridgeContract.schemaVersion)
        XCTAssertEqual(request.appearance, .dark)
        XCTAssertEqual(request.mermaidTheme, "dark")
        // The session token is reused across the window's renders (asset authority).
        XCTAssertEqual(request.renderToken, "doc-session-token-01")
        XCTAssertNil(request.preRendered)
        XCTAssertFalse(request.inputTruncated)
    }

    func testDocumentRequestDefaultTokenMatchesContractPattern() {
        let request = RenderRequestFactory.documentRequest(
            markdown: "x",
            settings: .defaults,
            view: ViewState(interaction: .reading, surface: .rendered),
            documentRevision: 1,
            appearance: .light,
            editingEnabled: true)
        XCTAssertTrue(matchesTokenPattern(request.renderToken))
        XCTAssertEqual(request.mermaidTheme, "default")
    }

    func testDocumentRequestWithholdsEditingForASaveRefusedDocument() {
        // A document whose saves are all refused renders read-only: no block
        // editing, export still granted, web toolbar still suppressed.
        let view = ViewState(interaction: .reading, surface: .rendered)
        let request = RenderRequestFactory.documentRequest(
            markdown: "A\n",
            settings: .defaults,
            view: view,
            documentRevision: 3,
            appearance: .light,
            editingEnabled: false,
            renderToken: "doc-session-token-02")
        XCTAssertEqual(
            request.capabilities,
            HostCapabilities(editing: false, export: true, webToolbar: false))
        XCTAssertEqual(request.view, view)
    }

    func testExplicitTokenIsRespected() {
        let request = RenderRequestFactory.request(
            markdown: "x",
            view: ViewState(interaction: .reading, surface: .rendered),
            capabilities: HostCapabilities(editing: false, export: false, webToolbar: true),
            appearance: .light,
            flavorProfile: Settings.defaults.flavorProfile,
            theme: Settings.defaults.themeSpec,
            settings: Settings.defaults.renderSettings,
            mermaidTheme: "default",
            renderToken: "correlated-token-0001")
        XCTAssertEqual(request.renderToken, "correlated-token-0001")
    }
}
