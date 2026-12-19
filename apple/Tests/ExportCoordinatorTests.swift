//
//  ExportCoordinatorTests.swift
//  mdpreview — Tests
//
//  Single-flight at ENTRY: the export gate closes the
//  moment an export is accepted — BEFORE the save panel shows — so a second Export
//  menu action while the panel is still pending is refused, and the gate reopens on
//  cancel. The panel presenter is injected so no real sheet is ever shown.
//

import XCTest
import AppKit
import WebKit

@MainActor
final class ExportCoordinatorTests: XCTestCase {

    private final class PanelCapture {
        var pendingResponses: [(NSApplication.ModalResponse) -> Void] = []
        var presentCount = 0
    }

    private func makeCoordinator(capture: PanelCapture) -> ExportCoordinator {
        ExportCoordinator(presentSavePanel: { _, _, handler in
            capture.presentCount += 1
            capture.pendingResponses.append(handler)
        })
    }

    private func makeContext() -> ExportCoordinator.Context {
        // DOCX needs no webview/web bundle — the pure entry-gate path under test.
        ExportCoordinator.Context(
            window: NSWindow(),
            document: makeTestDocument(),
            host: nil,
            webDirectoryURL: nil,
            renderToken: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
    }

    func testSecondExportWhilePanelPendingIsRefused() {
        let capture = PanelCapture()
        let coordinator = makeCoordinator(capture: capture)
        let context = makeContext()

        XCTAssertTrue(coordinator.export(.docx, context: context))
        XCTAssertTrue(coordinator.isExportInFlight, "gate must close BEFORE the panel resolves")
        XCTAssertEqual(capture.presentCount, 1)

        // The panel is still pending: a second attempt (any format) is refused
        // without presenting another panel.
        XCTAssertFalse(coordinator.export(.docx, context: context))
        XCTAssertFalse(coordinator.export(.odt, context: context))
        XCTAssertEqual(capture.presentCount, 1)
    }

    func testCancellingThePanelReopensTheGate() {
        let capture = PanelCapture()
        let coordinator = makeCoordinator(capture: capture)
        let context = makeContext()

        XCTAssertTrue(coordinator.export(.docx, context: context))
        capture.pendingResponses.removeLast()(.cancel)
        XCTAssertFalse(coordinator.isExportInFlight, "cancel must release the gate")

        // A fresh export is accepted again.
        XCTAssertTrue(coordinator.export(.docx, context: context))
        XCTAssertEqual(capture.presentCount, 2)
    }

    func testWebFormatWithoutWebViewIsRefusedWithoutClosingTheGate() {
        let capture = PanelCapture()
        let coordinator = makeCoordinator(capture: capture)
        let context = makeContext()   // host nil + webDirectoryURL nil

        XCTAssertFalse(coordinator.export(.html, context: context))
        XCTAssertFalse(coordinator.isExportInFlight)
        XCTAssertEqual(capture.presentCount, 0)

        // The refusal did not wedge the gate: a valid export still proceeds.
        XCTAssertTrue(coordinator.export(.docx, context: context))
    }

    // MARK: - Frozen asset scope (HTML export reuses the live resolver's scope)

    /// HTML export reads the scope from the AssetResolver actually registered on the window's
    /// webview — the one the preview streams from — so it is the FROZEN scope, not a
    /// re-discovery from the document URL.
    func testLiveAssetScopeIsTheHostResolversFrozenScope() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-exportscope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let doc = dir.appendingPathComponent("doc.md")
        try Data("# d".utf8).write(to: doc)

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let host = WebPreviewHost(webDirectoryURL: dir, assetResolver: resolver)
        XCTAssertEqual(ExportCoordinator.liveAssetScope(of: host.webView), resolver.frozenScope)
        XCTAssertNil(ExportCoordinator.liveAssetScope(of: WKWebView()))
    }

    // MARK: - Warnings sheet composition (M3 a11y — the text VoiceOver reads)

    func testWarningsSheetTitlePluralizesNotes() {
        XCTAssertEqual(
            ExportCoordinator.warningsSheetTitle(.docx, count: 1),
            "Exported Word (.docx) with 1 note")
        XCTAssertEqual(
            ExportCoordinator.warningsSheetTitle(.docx, count: 3),
            "Exported Word (.docx) with 3 notes")
    }

    func testWarningsSheetBodyListsEveryWarningAsItsOwnBulletLine() {
        let body = ExportCoordinator.warningsSheetBody(["first", "second"])
        XCTAssertEqual(body, "• first\n• second")
    }

    func testWarningsSheetBodyTruncatesPastTheCapWithACountLine() {
        let warnings = (1...25).map { "warning \($0)" }
        let body = ExportCoordinator.warningsSheetBody(warnings)
        let lines = body.components(separatedBy: "\n")
        XCTAssertEqual(lines.count, ExportCoordinator.warningsSheetListCap + 1)
        XCTAssertEqual(lines.first, "• warning 1")
        XCTAssertEqual(lines[ExportCoordinator.warningsSheetListCap - 1], "• warning 20")
        XCTAssertEqual(lines.last, "… and 5 more")
    }
}
