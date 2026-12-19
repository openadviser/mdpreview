//
//  TestDocuments.swift
//  mdpreview — Tests
//
//  Every MarkdownDocument a test creates goes through these helpers.
//
//  MarkdownDocument autosaves in place, so a document left dirty when its test
//  ends schedules an implicit autosave that fires seconds later, during some
//  other test's run-loop wait. If that autosave fails (its temporary folder is
//  gone, or its encoding refuses writes), NSDocument presents the error. The test
//  bundle is hostless, so there is no window for a sheet: AppKit falls back to
//  NSAlert.runModal and the run hangs until CI kills the job.
//

import XCTest

extension XCTestCase {

    /// A new, untitled document that is cleaned up when the test ends.
    func makeTestDocument() -> MarkdownDocument {
        cleanUpAtTeardown(MarkdownDocument())
    }

    /// Clears the document's changes and closes it when the test ends, so no
    /// implicit autosave outlives the test.
    @discardableResult
    func cleanUpAtTeardown(_ document: MarkdownDocument) -> MarkdownDocument {
        addTeardownBlock {
            document.updateChangeCount(.changeCleared)
            document.close()
        }
        return document
    }
}
