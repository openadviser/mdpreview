//
//  DocumentMenuCommandTests.swift
//  mdpreview — Tests
//
//  Locks the File-menu document commands added to the SwiftUI `.commands`
//  (Save… ⌘S, Duplicate ⇧⌘S, Revert To Saved): they are the standard NSDocument
//  responder-chain actions, MarkdownDocument handles them, and dispatch validates on
//  invocation (SwiftUI menu buttons are never NSMenuItem-validated). ⌘S's
//  `saveDocument:` is AppKit's own mapping onto `save(to:ofType:for:completionHandler:)`;
//  the settle-before-save behaviour behind it is covered by SaveSettlePolicyTests
//  (driven asynchronously there — a synchronous `saveDocument:` send has no event loop
//  in this host-less bundle and can block the suite).
//

import XCTest
import AppKit

@MainActor
final class DocumentMenuCommandTests: XCTestCase {

    private let markdownType = "net.daringfireball.markdown"

    // MARK: Fakes

    /// Responds to saveDocument: and answers validation with a fixed verdict.
    private final class ValidatingTarget: NSObject, NSMenuItemValidation {
        let enabled: Bool
        private(set) var validatedActions: [Selector] = []
        init(enabled: Bool) { self.enabled = enabled }
        @objc func saveDocument(_ sender: Any?) {}
        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
            if let action = menuItem.action { validatedActions.append(action) }
            return enabled
        }
    }

    private func makeFileBackedDocument(_ text: String) throws -> (MarkdownDocument, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocumentMenuCommandTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("doc.md")
        try Data(text.utf8).write(to: fileURL)
        return (cleanUpAtTeardown(try MarkdownDocument(contentsOf: fileURL, ofType: markdownType)), fileURL)
    }

    // MARK: Selectors

    func testCommandsAreTheStandardNSDocumentActions() {
        XCTAssertEqual(NSStringFromSelector(DocumentMenuCommand.save), "saveDocument:")
        XCTAssertEqual(NSStringFromSelector(DocumentMenuCommand.duplicate), "duplicateDocument:")
        XCTAssertEqual(NSStringFromSelector(DocumentMenuCommand.revertToSaved), "revertDocumentToSaved:")
    }

    func testMarkdownDocumentHandlesEveryCommand() {
        // autosavesInPlace documents get Duplicate (not Save As) on ⇧⌘S.
        XCTAssertTrue(MarkdownDocument.autosavesInPlace)
        let document = makeTestDocument()
        for action in [DocumentMenuCommand.save, DocumentMenuCommand.duplicate, DocumentMenuCommand.revertToSaved] {
            XCTAssertTrue(document.responds(to: action), NSStringFromSelector(action))
        }
    }

    // MARK: Validation on invocation

    func testTargetThatDoesNotRespondIsDisabled() {
        XCTAssertFalse(DocumentMenuCommand.isEnabled(DocumentMenuCommand.save, on: NSObject()))
    }

    func testTargetMenuValidationIsConsulted() {
        let disabled = ValidatingTarget(enabled: false)
        XCTAssertFalse(DocumentMenuCommand.isEnabled(DocumentMenuCommand.save, on: disabled))
        XCTAssertEqual(disabled.validatedActions, [DocumentMenuCommand.save])

        let enabled = ValidatingTarget(enabled: true)
        XCTAssertTrue(DocumentMenuCommand.isEnabled(DocumentMenuCommand.save, on: enabled))
    }

    func testSaveIsEnabledOnAnOpenDocument() throws {
        let (document, _) = try makeFileBackedDocument("one\n")
        XCTAssertTrue(DocumentMenuCommand.isEnabled(DocumentMenuCommand.save, on: document))
        XCTAssertTrue(DocumentMenuCommand.isEnabled(DocumentMenuCommand.duplicate, on: document))
    }

    func testRevertIsDisabledWhenThereIsNothingToRevertTo() {
        // Never-saved document: no file on disk → Revert To Saved must beep, not act.
        let document = makeTestDocument()
        XCTAssertFalse(DocumentMenuCommand.isEnabled(DocumentMenuCommand.revertToSaved, on: document))
    }

    func testNothingIsSentWithoutAFocusedDocumentWindow() {
        // No key/main document window → no responder handles saveDocument: → the
        // caller beeps instead of silently doing nothing.
        XCTAssertFalse(DocumentMenuCommand.send(DocumentMenuCommand.save))
    }
}
