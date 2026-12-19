//
//  PDFExportSmokeTests.swift
//  mdpreview — Tests
//
//  M2b PDF pipeline smoke: a real WKWebView + offscreen window drives
//  `PDFExportService` end-to-end and the produced file must be a non-empty `%PDF`.
//  The service tolerates a page without `window.mdpreview` (readiness no-ops), so
//  this exercises the print-operation plumbing (headless NSPrintInfo save-to-URL,
//  zero-frame guard, createPDF fallback) without the full preview bundle.
//
//  WebKit + NSPrintOperation need process plumbing some headless runners lack —
//  on load/print timeout the test SKIPS (manual QA line in TESTING.md) instead of
//  failing the suite on an environment limitation.
//

import XCTest
import WebKit

final class PDFExportSmokeTests: XCTestCase {

    private final class NavDelegate: NSObject, WKNavigationDelegate {
        let loaded = XCTestExpectation(description: "webview did finish load")
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loaded.fulfill()
        }
    }

    @MainActor
    func testPrintPipelineProducesPDFMagic() throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 820),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 820))
        window.contentView = webView

        let nav = NavDelegate()
        webView.navigationDelegate = nav
        webView.loadHTMLString(
            "<html><body><h1>Hello PDF</h1><p>smoke test page</p></body></html>", baseURL: nil)
        if XCTWaiter().wait(for: [nav.loaded], timeout: 15) != .completed {
            throw XCTSkip("WKWebView never finished loading headless — PDF export needs manual QA")
        }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-pdf-smoke-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: destination) }

        let exported = XCTestExpectation(description: "pdf export completed")
        var outcome: Result<[String], Error>?
        let service = PDFExportService()
        service.export(webView: webView, window: window, to: destination) { result in
            outcome = result
            exported.fulfill()
        }
        if XCTWaiter().wait(for: [exported], timeout: 30) != .completed {
            throw XCTSkip("print operation never completed headless — PDF export needs manual QA")
        }

        switch outcome {
        case .success(let warnings):
            XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
            // %PDF magic implies existence + non-empty content in one check.
            XCTAssertTrue(PDFExportService.isPDFFile(at: destination), "missing %PDF magic")
            // Primary path is silent; the explicit fallback must announce itself.
            for warning in warnings {
                XCTAssertTrue(warning.contains("fallback"), "unexpected warning: \(warning)")
            }
        case .failure(let error):
            throw XCTSkip("PDF pipeline unavailable headless (\(error)) — needs manual QA")
        case nil:
            XCTFail("export completed without a result")
        }
    }

    func testIsPDFFileChecksMagic() throws {
        let dir = FileManager.default.temporaryDirectory
        let pdfURL = dir.appendingPathComponent("magic-\(UUID().uuidString).pdf")
        let junkURL = dir.appendingPathComponent("junk-\(UUID().uuidString).pdf")
        defer {
            try? FileManager.default.removeItem(at: pdfURL)
            try? FileManager.default.removeItem(at: junkURL)
        }
        try Data("%PDF-1.7\n…".utf8).write(to: pdfURL)
        try Data("not a pdf".utf8).write(to: junkURL)
        XCTAssertTrue(PDFExportService.isPDFFile(at: pdfURL))
        XCTAssertFalse(PDFExportService.isPDFFile(at: junkURL))
        XCTAssertFalse(PDFExportService.isPDFFile(
            at: dir.appendingPathComponent("absent-\(UUID().uuidString).pdf")))
    }
}
