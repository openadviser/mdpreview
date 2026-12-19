//
//  PDFExportService.swift
//  mdpreview — App/Export
//
//  PDF export (v1.1 plan, "Export"): `webView.printOperation(with:)` is the PRIMARY
//  path — real pagination driven by themes/print.css (media="print": @page margins,
//  break-inside/after rules, forced light palette, hidden chrome). Headless config:
//  no print panel, no progress panel, `.jobSavingURL` disposition. Printed from the
//  document window's ONSCREEN webview after export readiness (the same
//  `prepareExportHTML` waits: render-complete + fonts.ready + Mermaid settle) — and
//  the operation view gets an explicit non-zero frame (the macOS 13 zero-frame
//  landmine renders blank pages otherwise).
//
//  `webView.createPDF` is the EXPLICIT FALLBACK ONLY (wired + logged + warned): it
//  produces a single long page (no print.css pagination), used when the print
//  operation fails or the webview has no window to run the operation against.
//

import WebKit

@MainActor
final class PDFExportService: NSObject {

    enum Failure: LocalizedError {
        case notReady(String)
        case printFailed(String)

        var errorDescription: String? {
            switch self {
            case .notReady(let message):
                return "The document is not ready to print: \(message)"
            case .printFailed(let message):
                return "PDF export failed: \(message)"
            }
        }
    }

    /// Non-zero fallback page frame for the print-operation view (macOS 13 landmine).
    static let fallbackOperationFrame = NSRect(x: 0, y: 0, width: 612, height: 792)

    private var activeCompletion: ((Result<[String], Error>) -> Void)?
    private var activeDestination: URL?
    private weak var activeWebView: WKWebView?
    /// Keeps `self` (and the in-flight NSPrintOperation delegate target) alive for
    /// the duration of one export.
    private var retainDuringPrint: PDFExportService?

    /// Waits for export readiness, then prints headlessly to `destination`.
    /// `completion` runs on the MAIN queue with pipeline warnings (e.g. fallback
    /// engaged) or the first error.
    func export(
        webView: WKWebView,
        window: NSWindow?,
        to destination: URL,
        completion: @escaping (Result<[String], Error>) -> Void
    ) {
        guard activeCompletion == nil else {
            completion(.failure(Failure.printFailed("another PDF export is already running")))
            return
        }
        // Readiness: the SAME settle contract as the HTML capture (render-complete,
        // fonts.ready, Mermaid) — the capture string itself stays in the page.
        let readiness = """
        if (window.mdpreview && typeof window.mdpreview.prepareExportHTML === 'function') {
          await window.mdpreview.prepareExportHTML({});
        }
        return true;
        """
        webView.callAsyncJavaScript(readiness, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            if case .failure(let error) = result {
                completion(.failure(Failure.notReady(error.localizedDescription)))
                return
            }
            self.runPrintOperation(
                webView: webView, window: window, destination: destination, completion: completion)
        }
    }

    private func runPrintOperation(
        webView: WKWebView,
        window: NSWindow?,
        destination: URL,
        completion: @escaping (Result<[String], Error>) -> Void
    ) {
        // The print operation must run modal against a window; without one the
        // fallback still produces a (single-page) PDF rather than failing silently.
        guard let hostWindow = window ?? webView.window else {
            NSLog("[mdpreview] PDF export: no window for printOperation; using createPDF fallback")
            createPDFFallback(
                webView: webView, destination: destination,
                reason: "no window available for the print operation", completion: completion)
            return
        }

        let printInfo = NSPrintInfo(dictionary: [
            .jobDisposition: NSPrintInfo.JobDisposition.save,
            .jobSavingURL: destination,
        ])
        // print.css owns the page margins (@page) — zero the NSPrintInfo margins so
        // the two never stack.
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = false

        let operation = webView.printOperation(with: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        // macOS 13 zero-frame landmine: an unsized operation view prints blank.
        let size = webView.bounds.isEmpty ? Self.fallbackOperationFrame.size : webView.bounds.size
        operation.view?.frame = NSRect(origin: .zero, size: size)

        activeCompletion = completion
        activeDestination = destination
        activeWebView = webView
        retainDuringPrint = self

        operation.runModal(
            for: hostWindow,
            delegate: self,
            didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
            contextInfo: nil)
    }

    @objc private func printOperationDidRun(
        _ printOperation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        guard let completion = activeCompletion, let destination = activeDestination else { return }
        let webView = activeWebView
        activeCompletion = nil
        activeDestination = nil
        activeWebView = nil
        retainDuringPrint = nil

        if success, Self.isPDFFile(at: destination) {
            completion(.success([]))
            return
        }
        NSLog("[mdpreview] PDF export: printOperation failed (success=%d); using createPDF fallback",
              success ? 1 : 0)
        guard let webView else {
            completion(.failure(Failure.printFailed("the print operation did not produce a PDF")))
            return
        }
        createPDFFallback(
            webView: webView, destination: destination,
            reason: "the print operation did not produce a PDF", completion: completion)
    }

    /// Explicit fallback path (plan): single long page, no print.css pagination —
    /// surfaced as a warning so the fidelity loss is loud.
    private func createPDFFallback(
        webView: WKWebView,
        destination: URL,
        reason: String,
        completion: @escaping (Result<[String], Error>) -> Void
    ) {
        webView.createPDF(configuration: .init()) { result in
            switch result {
            case .failure(let error):
                completion(.failure(Failure.printFailed(
                    "\(reason); fallback also failed: \(error.localizedDescription)")))
            case .success(let data):
                do {
                    try data.write(to: destination, options: .atomic)
                    completion(.success([
                        "PDF produced by the fallback snapshot (single page, no pagination): \(reason)",
                    ]))
                } catch {
                    completion(.failure(Failure.printFailed(error.localizedDescription)))
                }
            }
        }
    }

    /// `%PDF` magic check on the produced file (non-empty + correct header).
    nonisolated static func isPDFFile(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 5) else { return false }
        defer { try? handle.close() }
        return head.starts(with: Array("%PDF-".utf8))
    }
}
