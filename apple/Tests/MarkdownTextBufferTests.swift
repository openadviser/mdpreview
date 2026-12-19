//
//  MarkdownTextBufferTests.swift
//  mdpreview — Tests
//
//  Locks the M1b splice-engine semantics: 0-based end-exclusive line ranges, LF/CRLF
//  dominant-ending preservation, no-final-newline handling, EOF insertion, deletions,
//  and typed rejection of invalid ranges (never trapping).
//

import XCTest

final class MarkdownTextBufferTests: XCTestCase {

    private func replaced(
        _ text: String, _ start: Int, _ end: Int, _ replacement: String,
        file: StaticString = #filePath, line: UInt = #line
    ) -> String {
        var buffer = MarkdownTextBuffer(text: text)
        do {
            try buffer.replaceLines(from: start, to: end, with: replacement)
        } catch {
            XCTFail("unexpected throw: \(error)", file: file, line: line)
        }
        return buffer.text
    }

    // MARK: Line index

    func testLineIndexLF() {
        let buffer = MarkdownTextBuffer(text: "a\nb\nc\n")
        XCTAssertEqual(buffer.lineCount, 3)
        XCTAssertEqual(buffer.lineEnding, .lf)
        XCTAssertTrue(buffer.endsWithNewline)
        XCTAssertEqual(buffer.line(at: 0), "a")
        XCTAssertEqual(buffer.line(at: 2), "c")
        XCTAssertNil(buffer.line(at: 3))
        XCTAssertNil(buffer.line(at: -1))
    }

    func testLineIndexNoFinalNewline() {
        let buffer = MarkdownTextBuffer(text: "a\nb\nc")
        XCTAssertEqual(buffer.lineCount, 3)
        XCTAssertFalse(buffer.endsWithNewline)
        XCTAssertEqual(buffer.line(at: 2), "c")
    }

    func testLineIndexCRLF() {
        let buffer = MarkdownTextBuffer(text: "a\r\nb\r\n")
        XCTAssertEqual(buffer.lineCount, 2)
        XCTAssertEqual(buffer.lineEnding, .crlf)
        XCTAssertEqual(buffer.line(at: 0), "a")  // content excludes terminator
    }

    func testEmptyDocument() {
        let buffer = MarkdownTextBuffer(text: "")
        XCTAssertEqual(buffer.lineCount, 0)
        XCTAssertEqual(buffer.lineEnding, .lf)
        XCTAssertFalse(buffer.endsWithNewline)
    }

    func testTrailingNewlineDoesNotCreateExtraLine() {
        // "a\n\n" = "a" + empty line, both terminated — 2 lines, not 3.
        let buffer = MarkdownTextBuffer(text: "a\n\n")
        XCTAssertEqual(buffer.lineCount, 2)
        XCTAssertEqual(buffer.line(at: 1), "")
    }

    func testDominantEndingMajorityCRLF() {
        XCTAssertEqual(MarkdownTextBuffer(text: "a\r\nb\r\nc\nd").lineEnding, .crlf)
    }

    func testDominantEndingTieFallsBackToLF() {
        XCTAssertEqual(MarkdownTextBuffer(text: "a\r\nb\nc").lineEnding, .lf)
    }

    // MARK: Replacements (LF)

    func testReplaceFirstLine() {
        XCTAssertEqual(replaced("a\nb\nc\n", 0, 1, "X"), "X\nb\nc\n")
    }

    func testReplaceMiddleLine() {
        XCTAssertEqual(replaced("a\nb\nc\n", 1, 2, "X"), "a\nX\nc\n")
    }

    func testReplaceLastLineTerminatedDocKeepsFinalNewline() {
        XCTAssertEqual(replaced("a\nb\nc\n", 2, 3, "X"), "a\nb\nX\n")
    }

    func testReplaceLastLineUnterminatedDocStaysUnterminated() {
        XCTAssertEqual(replaced("a\nb\nc", 2, 3, "X"), "a\nb\nX")
    }

    func testReplaceAllLines() {
        XCTAssertEqual(replaced("a\nb\nc\n", 0, 3, "X\nY"), "X\nY\n")
        XCTAssertEqual(replaced("a\nb\nc", 0, 3, "X\nY"), "X\nY")
    }

    func testMultiLineReplacementInMiddle() {
        XCTAssertEqual(replaced("a\nb\nc\n", 1, 2, "x\ny\nz"), "a\nx\ny\nz\nc\n")
    }

    func testReplacementWithExplicitTrailingNewlineIsKept() {
        // Editor explicitly terminated the block: unterminated doc gains a final newline.
        XCTAssertEqual(replaced("a\nb", 1, 2, "X\n"), "a\nX\n")
    }

    // MARK: Deletion (empty replacement)

    func testDeleteMiddleLine() {
        XCTAssertEqual(replaced("a\nb\nc\n", 1, 2, ""), "a\nc\n")
    }

    func testDeleteAllLines() {
        XCTAssertEqual(replaced("a\nb\nc\n", 0, 3, ""), "")
    }

    func testDeleteUnterminatedLastLineLeavesPrecedingTerminator() {
        // Whole-line deletion removes the lines + their terminators; the previous
        // line's terminator now ends the document.
        XCTAssertEqual(replaced("a\nb", 1, 2, ""), "a\n")
    }

    func testEmptyReplacementOnEmptyRangeIsNoOp() {
        XCTAssertEqual(replaced("a\nb\n", 1, 1, ""), "a\nb\n")
    }

    // MARK: Insertion

    func testInsertBetweenLines() {
        XCTAssertEqual(replaced("a\nb\n", 1, 1, "x"), "a\nx\nb\n")
    }

    func testInsertAtEOFTerminatedDocPreservesFinalNewline() {
        XCTAssertEqual(replaced("a\nb\n", 2, 2, "c"), "a\nb\nc\n")
    }

    func testInsertAtEOFUnterminatedDocTerminatesPreviousLine() {
        XCTAssertEqual(replaced("a\nb", 2, 2, "c"), "a\nb\nc")
    }

    func testInsertIntoEmptyDocument() {
        XCTAssertEqual(replaced("", 0, 0, "hello\nworld"), "hello\nworld")
    }

    // MARK: CRLF preservation

    func testCRLFReplacementConvertsReplacementNewlines() {
        XCTAssertEqual(replaced("a\r\nb\r\n", 0, 1, "x\ny"), "x\r\ny\r\nb\r\n")
    }

    func testCRLFUnterminatedLastLineEdit() {
        XCTAssertEqual(replaced("a\r\nb", 1, 2, "X"), "a\r\nX")
    }

    func testCRLFInsertAtEOF() {
        XCTAssertEqual(replaced("a\r\nb\r\n", 2, 2, "c"), "a\r\nb\r\nc\r\n")
    }

    func testCRLFReplacementInputToleratedAndNormalized() {
        XCTAssertEqual(replaced("a\nb\n", 0, 1, "x\r\ny"), "x\ny\nb\n")
    }

    func testMixedEndingsUntouchedLinesKeepOriginalBytes() {
        // CRLF-dominant doc with one LF line: edits elsewhere must not rewrite it.
        XCTAssertEqual(replaced("a\r\nb\r\nc\nd", 0, 1, "z"), "z\r\nb\r\nc\nd")
    }

    func testLineEndingStickyAfterFullDeletion() {
        var buffer = MarkdownTextBuffer(text: "a\r\nb\r\n")
        try? buffer.replaceLines(from: 0, to: 2, with: "")
        XCTAssertEqual(buffer.text, "")
        try? buffer.replaceLines(from: 0, to: 0, with: "x\ny")
        XCTAssertEqual(buffer.text, "x\r\ny")
    }

    // MARK: Validation (typed errors, buffer untouched)

    private func assertRejected(
        _ text: String, _ start: Int, _ end: Int,
        expecting expected: MarkdownTextBuffer.EditError,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        var buffer = MarkdownTextBuffer(text: text)
        XCTAssertThrowsError(
            try buffer.replaceLines(from: start, to: end, with: "X"), file: file, line: line
        ) { error in
            XCTAssertEqual(error as? MarkdownTextBuffer.EditError, expected, file: file, line: line)
        }
        XCTAssertEqual(buffer.text, text, "buffer must be unchanged on throw", file: file, line: line)
    }

    func testEndPastEOFRejected() {
        assertRejected("a\nb\nc\n", 0, 4,
                       expecting: .rangeOutOfBounds(startLine: 0, endLine: 4, lineCount: 3))
    }

    func testStartPastEOFRejected() {
        assertRejected("a\nb\nc\n", 4, 4,
                       expecting: .rangeOutOfBounds(startLine: 4, endLine: 4, lineCount: 3))
    }

    func testNegativeStartRejected() {
        assertRejected("a\nb\nc\n", -1, 1,
                       expecting: .rangeOutOfBounds(startLine: -1, endLine: 1, lineCount: 3))
    }

    func testInvertedRangeRejected() {
        assertRejected("a\nb\nc\n", 2, 1,
                       expecting: .invertedRange(startLine: 2, endLine: 1))
    }

    func testAnyNonEmptyRangeOnEmptyDocumentRejected() {
        assertRejected("", 0, 1,
                       expecting: .rangeOutOfBounds(startLine: 0, endLine: 1, lineCount: 0))
    }
}
