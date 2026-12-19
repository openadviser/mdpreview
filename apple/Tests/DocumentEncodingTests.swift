//
//  DocumentEncodingTests.swift
//  mdpreview — Tests
//
//  The conservative encoding policy: BOM-less UTF-16 / UTF-32 in NUL-bearing data
//  is displayed in its most plausible reading but never written; an exact,
//  byte-order-specific `com.apple.TextEncoding` declaration makes it writable (and
//  wins over a valid-UTF-8 reading, so the app's own saves reopen correctly); the
//  refuse-writes rule for NUL-bearing data no encoding explains, for NUL-free data
//  that is also BOM-less wide text, and for a BOM that conflicts with the
//  declaration; the save backstop (bytes must reopen as the same text, encoding and
//  BOM state, writable); and file-backed save / autosave of text the original
//  encoding cannot represent exactly (legacy look-alike substitution included):
//  the save fails, the bytes on disk are unchanged, and the document stays dirty.
//

import XCTest

final class DocumentEncodingTests: XCTestCase {

    private let markdownType = "net.daringfireball.markdown"

    private func open(_ data: Data) throws -> MarkdownDocument {
        let document = makeTestDocument()
        try document.read(from: data, ofType: markdownType)
        return document
    }

    private func openFile(_ url: URL) throws -> MarkdownDocument {
        cleanUpAtTeardown(try MarkdownDocument(contentsOf: url, ofType: markdownType))
    }

    // MARK: BOM-less UTF-16 without a declaration (display only)

    func testBOMlessUTF16LEASCIIOpensWithoutNULsButRefusesWrites() throws {
        // The reported case: 41 00 0A 00 is valid UTF-8 ("A", NUL, LF, NUL).
        let document = try open(Data([0x41, 0x00, 0x0A, 0x00]))
        XCTAssertEqual(document.markdownText, "A\n")
        XCTAssertEqual(
            document.fileEncoding,
            MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false, refusesWrites: true))
        assertUndeterminedEncodingError { _ = try document.data(ofType: self.markdownType) }
    }

    func testBOMlessUTF16DisplaysCorrectlyButRefusesWrites() throws {
        let cases: [(String.Encoding, String)] = [
            (.utf16LittleEndian, "# Notes\nplain ascii\n"),
            (.utf16BigEndian, "# Notes\nplain ascii\n"),
            (.utf16LittleEndian, "# Grüße ✓\r\nzwei 😀\r\n"),
            (.utf16BigEndian, "# Grüße ✓\r\nzwei 😀\r\n"),
        ]
        for (encoding, text) in cases {
            let source = try XCTUnwrap(text.data(using: encoding))
            XCTAssertNotEqual(source.prefix(2), Data([0xFF, 0xFE]))
            XCTAssertNotEqual(source.prefix(2), Data([0xFE, 0xFF]))
            let document = try open(source)

            XCTAssertEqual(document.markdownText, text, "\(encoding)")
            XCTAssertFalse(document.markdownText.unicodeScalars.contains("\u{0}"))
            XCTAssertEqual(
                document.fileEncoding,
                MarkdownFileEncoding(encoding: encoding, hasBOM: false, refusesWrites: true))
            try document.applyBlockEdit(startLine: 1, endLine: 2, text: "typed ü €")
            assertUndeterminedEncodingError { _ = try document.data(ofType: self.markdownType) }
        }
    }

    func testAutosaveOfUndeclaredBOMlessUTF16FailsAndLeavesDiskUntouched() throws {
        let original = Data([0x41, 0x00, 0x0A, 0x00])
        let url = try temporaryFile(original)
        let document = try openFile(url)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "Aé")

        let error = saveExpectingError(document, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertTrue(
            encodingError(in: error)?.localizedDescription.contains("couldn't be determined") == true,
            "\(String(describing: error))")
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertTrue(document.isDocumentEdited)
    }

    /// "一月一日\n": in the wrong byte order 一 (U+4E00) reads as "N" (U+004E), so the
    /// wrong order has MORE printable ASCII and more NULs in the "high" position.
    private let ichigatsu = "一月一日\n"

    func testCJKWithNewlineDisplaysInItsOwnByteOrder() throws {
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
            let source = try XCTUnwrap(ichigatsu.data(using: encoding))
            let decoded = MarkdownFileEncoding.decode(source)
            XCTAssertEqual(decoded.text, ichigatsu, "\(encoding)")
            XCTAssertEqual(
                decoded.encoding,
                MarkdownFileEncoding(encoding: encoding, hasBOM: false, refusesWrites: true))
        }
    }

    func testCJKWithoutWhitespaceRefusesWrites() throws {
        for text in ["一月一日", "一月"] {
            for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
                let source = try XCTUnwrap(text.data(using: encoding))
                let decoded = MarkdownFileEncoding.decode(source)
                XCTAssertTrue(decoded.encoding.refusesWrites, "\(text) \(encoding): \(decoded)")
            }
        }
    }

    func testWrongOrderSpaceEvidenceNeverGrantsWrites() throws {
        // "一\u{2000}月" (U+2000 EN QUAD): LE is 00 4E 00 20 08 67, whose BE reading
        // has an ASCII space. Neither byte order may open writable.
        let text = "一\u{2000}月"
        XCTAssertEqual(text.data(using: .utf16LittleEndian), Data([0x00, 0x4E, 0x00, 0x20, 0x08, 0x67]))
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian] {
            let document = try open(try XCTUnwrap(text.data(using: encoding)))
            XCTAssertTrue(document.fileEncoding.refusesWrites, "\(encoding)")
            XCTAssertFalse(document.fileEncoding.hasBOM)
            try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edit")
            assertUndeterminedEncodingError { _ = try document.data(ofType: self.markdownType) }
        }
    }

    func testUndecidableByteOrderShowsLittleEndianAndRefusesWrites() throws {
        // "一月" LE (00 4E 08 67) also reads as BE "N" + U+0867: no whitespace and
        // no implausible scalar in either reading.
        let decoded = MarkdownFileEncoding.decode(Data([0x00, 0x4E, 0x08, 0x67]))
        XCTAssertEqual(decoded.text, "一月")
        XCTAssertEqual(
            decoded.encoding,
            MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false, refusesWrites: true))
        assertUndeterminedEncodingError { _ = try decoded.encoding.encode(decoded.text) }
    }

    func testExplicitSaveOfUndeclaredBOMlessUTF16FailsAndKeepsDiskAndDirtyState() throws {
        let original = try XCTUnwrap(ichigatsu.data(using: .utf16LittleEndian))
        let url = try temporaryFile(original)
        let document = try openFile(url)
        XCTAssertEqual(document.markdownText, ichigatsu)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "二月 edit")

        let settler = IdleSettlerStub()
        document.addWindowController(settler)
        defer { document.removeWindowController(settler) }
        let error = saveExpectingError(document, to: url, operation: .saveOperation)
        XCTAssertTrue(
            encodingError(in: error)?.localizedDescription.contains("couldn't be determined") == true,
            "\(String(describing: error))")
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertTrue(document.isDocumentEdited)
    }

    // MARK: BOM-less UTF-16 with a byte-order-specific declaration (writable)

    func testDeclaredBOMlessUTF16OpensEditsAndSaves() throws {
        let cases: [(String.Encoding, String, String)] = [
            (.utf16LittleEndian, "utf-16le;335544576", "# Notes\nplain ascii\n"),
            (.utf16BigEndian, "UTF-16BE;268435712", "# Notes\nplain ascii\n"),
            (.utf16LittleEndian, "utf-16le;335544576", "# Grüße ✓\r\nzwei 😀\r\n"),
            (.utf16BigEndian, "UTF-16BE;268435712", "# Grüße ✓\r\nzwei 😀\r\n"),
        ]
        for (encoding, attribute, text) in cases {
            let context = "\(attribute) \(text.debugDescription)"
            let source = try XCTUnwrap(text.data(using: encoding))
            let url = try temporaryFile(source)
            try setTextEncodingAttribute(attribute, on: url)
            let document = try openFile(url)

            XCTAssertEqual(document.markdownText, text, context)
            XCTAssertEqual(
                document.fileEncoding, MarkdownFileEncoding(encoding: encoding, hasBOM: false), context)
            XCTAssertEqual(try document.data(ofType: markdownType), source, "unedited: byte-identical")

            try document.applyBlockEdit(startLine: 1, endLine: 2, text: "typed ü €")
            let lineBreak = text.contains("\r\n") ? "\r\n" : "\n"
            let edited = text.components(separatedBy: lineBreak)[0] + lineBreak + "typed ü €" + lineBreak
            save(document, to: url, operation: .autosaveInPlaceOperation)
            XCTAssertEqual(try Data(contentsOf: url), edited.data(using: encoding), context)
            XCTAssertEqual(MarkdownFileEncoding.declaredEncoding(ofFileAt: url), encoding, context)
        }
    }

    /// The app writes BOM-less UTF-16LE "扁" as 41 62 and declares UTF-16LE. Those
    /// bytes are also valid UTF-8 ("Ab"); the exact declaration must still win on
    /// reopen, or the next edit is written as UTF-8 (41 62 21, not 41 62 21 00).
    func testSaveReopenEditCycleKeepsDeclaredUTF16LE() throws {
        let url = try temporaryFile(Data([0x41, 0x62, 0x0A, 0x00]))
        try setTextEncodingAttribute("utf-16le;335544576", on: url)
        let document = try openFile(url)
        XCTAssertEqual(document.markdownText, "扁\n")
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false))

        // Remove the newline (Source editor write-through) and save.
        document.syncEditorText("扁")
        document.updateChangeCount(.changeDone)
        let settler = IdleSettlerStub()
        document.addWindowController(settler)
        save(document, to: url, operation: .saveOperation)
        document.removeWindowController(settler)
        XCTAssertEqual(try Data(contentsOf: url), Data([0x41, 0x62]))
        XCTAssertEqual(MarkdownFileEncoding.declaredEncoding(ofFileAt: url), .utf16LittleEndian)

        let reopened = try openFile(url)
        XCTAssertEqual(reopened.markdownText, "扁")
        XCTAssertEqual(
            reopened.fileEncoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false))
        try reopened.applyBlockEdit(startLine: 0, endLine: 1, text: "扁!")
        save(reopened, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertEqual(try Data(contentsOf: url), Data([0x41, 0x62, 0x21, 0x00]))

        let again = try openFile(url)
        XCTAssertEqual(again.markdownText, "扁!")
        XCTAssertEqual(again.fileEncoding.encoding, .utf16LittleEndian)
    }

    // MARK: Declared encoding (com.apple.TextEncoding)

    func testTextEncodingAttributeParsing() {
        XCTAssertEqual(
            MarkdownFileEncoding.encoding(fromTextEncodingAttribute: "utf-16le;335544576"),
            .utf16LittleEndian)
        XCTAssertEqual(
            MarkdownFileEncoding.encoding(fromTextEncodingAttribute: "UTF-16BE;268435712"),
            .utf16BigEndian)
        XCTAssertEqual(
            MarkdownFileEncoding.encoding(fromTextEncodingAttribute: "macintosh;0"), .macOSRoman)
        // Name only, or an unknown number: the IANA name is the fallback.
        XCTAssertEqual(MarkdownFileEncoding.encoding(fromTextEncodingAttribute: "utf-8"), .utf8)
        XCTAssertEqual(
            MarkdownFileEncoding.encoding(fromTextEncodingAttribute: "windows-1252;4294967294"),
            .windowsCP1252)
        XCTAssertNil(MarkdownFileEncoding.encoding(fromTextEncodingAttribute: "no-such-charset;"))
        XCTAssertNil(MarkdownFileEncoding.encoding(fromTextEncodingAttribute: ""))
    }

    func testDeclaredByteOrderIsHonouredOnOpen() throws {
        // BOM-less BE "一月" alone is undecidable (opens read-only); the attribute
        // settles it and the document is writable in BE.
        let source = try XCTUnwrap("一月".data(using: .utf16BigEndian))
        let url = try temporaryFile(source)
        try setTextEncodingAttribute("UTF-16BE;268435712", on: url)
        XCTAssertEqual(MarkdownFileEncoding.declaredEncoding(ofFileAt: url), .utf16BigEndian)

        let document = try openFile(url)
        XCTAssertEqual(document.markdownText, "一月")
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .utf16BigEndian, hasBOM: false))
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "二月")
        XCTAssertEqual(try document.data(ofType: markdownType), "二月".data(using: .utf16BigEndian))
    }

    func testDeclaredEightBitEncodingIsHonouredOnOpenAndRevert() throws {
        // 0x8E is "é" in Mac OS Roman but "Ž" in Windows-1252 (the undeclared guess).
        let roman = Data([0x63, 0x61, 0x66, 0x8E, 0x0A])
        XCTAssertEqual(MarkdownFileEncoding.decode(roman).text, "cafŽ\n")

        let url = try temporaryFile(roman)
        try setTextEncodingAttribute("macintosh;0", on: url)
        let document = try openFile(url)
        XCTAssertEqual(document.markdownText, "café\n")
        XCTAssertEqual(document.fileEncoding.encoding, .macOSRoman)

        // Revert re-reads through the same file path, attribute included.
        try Data([0x8E, 0x0A]).write(to: url)
        try setTextEncodingAttribute("macintosh;0", on: url)
        try document.revert(toContentsOf: url, ofType: markdownType)
        XCTAssertEqual(document.markdownText, "é\n")
    }

    func testDeclaredEncodingThatDoesNotFitTheBytesIsIgnored() throws {
        // Declared UTF-8, but the bytes are not valid UTF-8: detection decides.
        let url = try temporaryFile(Data([0x63, 0x61, 0x66, 0xE9, 0x0A]))
        try setTextEncodingAttribute("utf-8;134217984", on: url)
        let document = try openFile(url)
        XCTAssertEqual(document.markdownText, "café\n")
        XCTAssertEqual(document.fileEncoding.encoding, .windowsCP1252)
    }

    func testDeclaredASCIIOpensAsUTF8AndAcceptsNonASCIIEdits() throws {
        // Foundation's ASCII writers tag files "us-ascii;1536". ASCII is a subset of
        // UTF-8: opening as ASCII would make every non-ASCII edit unsaveable.
        let url = try temporaryFile(Data("# hi\n".utf8))
        try setTextEncodingAttribute("us-ascii;1536", on: url)
        XCTAssertEqual(MarkdownFileEncoding.declaredEncoding(ofFileAt: url), .ascii)

        let document = try openFile(url)
        XCTAssertEqual(document.fileEncoding, .utf8)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "é")
        XCTAssertEqual(try document.data(ofType: markdownType), Data("é\n".utf8))

        // The save re-declares what it actually wrote, not the stale ASCII tag.
        save(document, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertEqual(try Data(contentsOf: url), Data("é\n".utf8))
        XCTAssertEqual(textEncodingAttribute(of: url), "utf-8;134217984")
    }

    func testExactByteOrderDeclarationWinsOverValidUTF8() throws {
        // "Ab" (41 62) is valid UTF-8 and also exact, NUL-free UTF-16LE "扁".
        let ab = Data([0x41, 0x62])
        XCTAssertEqual(MarkdownFileEncoding.decode(ab).encoding, .utf8)
        let declared = MarkdownFileEncoding.decode(ab, declaredEncoding: .utf16LittleEndian)
        XCTAssertEqual(declared.text, "扁")
        XCTAssertEqual(declared.encoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false))

        // Data that is not valid UTF-8 takes the declared byte order too:
        // "二月" in BE is 4E 8C 67 08.
        let nulFree = try XCTUnwrap("二月".data(using: .utf16BigEndian))
        XCTAssertFalse(nulFree.contains(0))
        let decoded = MarkdownFileEncoding.decode(nulFree, declaredEncoding: .utf16BigEndian)
        XCTAssertEqual(decoded.text, "二月")
        XCTAssertEqual(decoded.encoding, MarkdownFileEncoding(encoding: .utf16BigEndian, hasBOM: false))

        // A declaration that does not fit the bytes exactly is still ignored: odd
        // length cannot be UTF-16.
        let odd = MarkdownFileEncoding.decode(Data("abc".utf8), declaredEncoding: .utf16LittleEndian)
        XCTAssertEqual(odd.text, "abc")
        XCTAssertEqual(odd.encoding, .utf8)
        // Byte-order-neutral UTF-16 says nothing about BOM-less byte order.
        XCTAssertEqual(MarkdownFileEncoding.decode(ab, declaredEncoding: .utf16).encoding, .utf8)
    }

    /// Saves replace the file, which drops its extended attributes; the document
    /// must re-declare the encoding, or the next open falls back to detection
    /// (read-only BE "一月", Windows-1252 instead of Mac OS Roman).
    func testDeclaredEncodingSurvivesSaveAndAutosave() throws {
        struct Fixture {
            let name: String
            let source: Data
            let attribute: String
            let encoding: String.Encoding
            let edit: String
            let expectedText: String
        }
        let fixtures = [
            Fixture(
                name: "Mac OS Roman", source: Data([0x63, 0x61, 0x66, 0x8E, 0x0A]),
                attribute: "macintosh;0", encoding: .macOSRoman,
                edit: "crème", expectedText: "crème\n"),
            Fixture(
                name: "UTF-16BE", source: try XCTUnwrap("一月".data(using: .utf16BigEndian)),
                attribute: "UTF-16BE;268435712", encoding: .utf16BigEndian,
                edit: "二月", expectedText: "二月"),
        ]
        let operations: [NSDocument.SaveOperationType] = [.saveOperation, .autosaveInPlaceOperation]
        for fixture in fixtures {
            for operation in operations {
                let context = "\(fixture.name), operation \(operation.rawValue)"
                let url = try temporaryFile(fixture.source)
                try setTextEncodingAttribute(fixture.attribute, on: url)
                let document = try openFile(url)
                XCTAssertEqual(document.fileEncoding.encoding, fixture.encoding, context)
                try document.applyBlockEdit(startLine: 0, endLine: 1, text: fixture.edit)

                let settler = IdleSettlerStub()
                document.addWindowController(settler)
                save(document, to: url, operation: operation)
                document.removeWindowController(settler)

                XCTAssertEqual(
                    try Data(contentsOf: url), fixture.expectedText.data(using: fixture.encoding), context)
                XCTAssertEqual(
                    MarkdownFileEncoding.declaredEncoding(ofFileAt: url), fixture.encoding, context)

                let reopened = try openFile(url)
                XCTAssertEqual(reopened.markdownText, fixture.expectedText, context)
                XCTAssertEqual(
                    reopened.fileEncoding,
                    MarkdownFileEncoding(encoding: fixture.encoding, hasBOM: false), context)
                XCTAssertFalse(reopened.fileEncoding.refusesWrites, context)
            }
        }
    }

    func testUndeclaredUTF8SaveAddsNoDeclaration() throws {
        let url = try temporaryFile(Data("# hi\n".utf8))
        let document = try openFile(url)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "é")
        save(document, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertEqual(try Data(contentsOf: url), Data("é\n".utf8))
        XCTAssertNil(textEncodingAttribute(of: url))
    }

    func testTextEncodingAttributeValueRoundTrips() {
        for encoding in [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian,
                         .utf32LittleEndian, .macOSRoman, .windowsCP1252, .isoLatin1] {
            let value = MarkdownFileEncoding.textEncodingAttributeValue(for: encoding)
            XCTAssertNotNil(value, "\(encoding)")
            XCTAssertEqual(
                value.flatMap(MarkdownFileEncoding.encoding(fromTextEncodingAttribute:)), encoding,
                "\(String(describing: value))")
        }
        XCTAssertEqual(MarkdownFileEncoding.textEncodingAttributeValue(for: .macOSRoman), "macintosh;0")
    }

    func testBOMReadingIsShownButAConflictingDeclarationRefusesWrites() {
        // Mac OS Roman also decodes EF BB BF "hi\n" exactly ("Ôªøhi\n"): two clean
        // readings disagree, so the BOM reading is shown and never written.
        let source = Data([0xEF, 0xBB, 0xBF]) + Data("hi\n".utf8)
        let decoded = MarkdownFileEncoding.decode(source, declaredEncoding: .macOSRoman)
        XCTAssertEqual(decoded.text, "hi\n")
        XCTAssertEqual(
            decoded.encoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: true, refusesWrites: true))

        // No conflict: the BOM's own encoding declared, or no declaration.
        for declared in [String.Encoding.utf8, .ascii, .utf16, .utf32] {
            XCTAssertEqual(
                MarkdownFileEncoding.decode(source, declaredEncoding: declared).encoding,
                MarkdownFileEncoding(encoding: .utf8, hasBOM: true), "\(declared)")
        }
        XCTAssertEqual(
            MarkdownFileEncoding.decode(source).encoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: true))
        // A declaration that does not decode the bytes exactly is no evidence:
        // seven bytes cannot be UTF-16.
        XCTAssertEqual(
            MarkdownFileEncoding.decode(source + Data("!".utf8), declaredEncoding: .utf16LittleEndian).encoding,
            MarkdownFileEncoding(encoding: .utf8, hasBOM: true))
    }

    /// Codex round 4: EF BB BF 41 is UTF-8 with a BOM, then "A". A stale UTF-16LE
    /// tag also reads it exactly ("믯䆿"); it used to win and accept writes.
    func testStaleWideDeclarationDoesNotOverrideAValidBOM() throws {
        let original = Data([0xEF, 0xBB, 0xBF, 0x41])
        for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
            let url = try temporaryFile(original)
            try setTextEncodingAttribute("utf-16le;335544576", on: url)
            let document = try openFile(url)
            XCTAssertEqual(document.markdownText, "A")
            XCTAssertEqual(
                document.fileEncoding,
                MarkdownFileEncoding(encoding: .utf8, hasBOM: true, refusesWrites: true))
            XCTAssertTrue(document.isSaveRefusedForEncoding)

            document.syncEditorText("A!")
            document.updateChangeCount(.changeDone)
            let error = saveFailing(document, to: url, operation: operation)
            XCTAssertTrue(
                encodingError(in: error)?.localizedDescription.contains("couldn't be determined") == true,
                "\(String(describing: error))")
            XCTAssertEqual(try Data(contentsOf: url), original, "operation \(operation.rawValue)")
            XCTAssertTrue(document.isDocumentEdited)
        }
    }

    /// The app writes declared BOM-less UTF-16LE text that starts with BOM-like
    /// code units. It either reopens as the same UTF-16LE text, or the save is
    /// refused; it never silently becomes UTF-8.
    func testDeclaredUTF16TextStartingWithBOMLikeUnitsRoundTripsOrIsRefused() throws {
        // "\u{BBEF}\u{41BF}" is EF BB BF 41: the UTF-8 BOM, then "A". Refused.
        let refused = "\u{BBEF}\u{41BF}"
        XCTAssertEqual(refused.data(using: .utf16LittleEndian), Data([0xEF, 0xBB, 0xBF, 0x41]))
        let original = Data([0x78, 0x00, 0x0A, 0x00])  // "x\n"
        for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
            let url = try temporaryFile(original)
            try setTextEncodingAttribute("utf-16le;335544576", on: url)
            let document = try openFile(url)
            XCTAssertEqual(
                document.fileEncoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false))
            document.syncEditorText(refused)
            document.updateChangeCount(.changeDone)
            let error = saveFailing(document, to: url, operation: operation)
            assertUnrepresentable(error, in: .utf16LittleEndian)
            XCTAssertEqual(try Data(contentsOf: url), original, "operation \(operation.rawValue)")
            XCTAssertTrue(document.isDocumentEdited)
        }

        // With a newline the bytes are EF BB BF 41 0A 00: the BOM reading holds
        // U+0000, so the declaration explains them. Saved and reopened unchanged.
        let url = try temporaryFile(original)
        try setTextEncodingAttribute("utf-16le;335544576", on: url)
        let document = try openFile(url)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: refused)
        save(document, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertEqual(try Data(contentsOf: url), Data([0xEF, 0xBB, 0xBF, 0x41, 0x0A, 0x00]))
        let reopened = try openFile(url)
        XCTAssertEqual(reopened.markdownText, refused + "\n")
        XCTAssertEqual(
            reopened.fileEncoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false))
    }

    func testDeclaredUTF16StartingWithAnotherEncodingsBOMBytesKeepsTheDeclaration() throws {
        // BOM-less UTF-16LE "\u{BBEF}\u{BF}a" is EF BB BF 00 61 00: the UTF-8 BOM,
        // then NUL "a" NUL. The exact declaration wins over that foreign BOM.
        // The UTF-8 BOM reading ("\0a\0") holds U+0000; the declared one is clean.
        let text = "\u{BBEF}\u{BF}a"
        let source = Data([0xEF, 0xBB, 0xBF, 0x00, 0x61, 0x00])
        XCTAssertEqual(text.data(using: .utf16LittleEndian), source)
        let url = try temporaryFile(source)
        try setTextEncodingAttribute("utf-16le;335544576", on: url)

        let document = try openFile(url)
        XCTAssertEqual(document.markdownText, text)
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: false))
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: text + "!")
        XCTAssertEqual(try document.data(ofType: markdownType), (text + "!").data(using: .utf16LittleEndian))
    }

    func testOwnBOMAndOtherByteOrderBOMStillOutrankAWideDeclaration() {
        // The declared encoding's own BOM is kept.
        let ownBOM = Data([0xFF, 0xFE, 0x41, 0x00, 0x0A, 0x00])
        XCTAssertEqual(
            MarkdownFileEncoding.decode(ownBOM, declaredEncoding: .utf16LittleEndian).encoding,
            MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: true))
        // A stale tag naming the other byte order would read the BOM as U+FFFE;
        // the BOM wins instead.
        let little = MarkdownFileEncoding.decode(ownBOM, declaredEncoding: .utf16BigEndian)
        XCTAssertEqual(little.text, "A\n")
        XCTAssertEqual(little.encoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: true))
        let bigBOM = Data([0xFE, 0xFF, 0x00, 0x41, 0x00, 0x0A])
        let big = MarkdownFileEncoding.decode(bigBOM, declaredEncoding: .utf16LittleEndian)
        XCTAssertEqual(big.text, "A\n")
        XCTAssertEqual(big.encoding, MarkdownFileEncoding(encoding: .utf16BigEndian, hasBOM: true))
    }

    // MARK: BOM-less UTF-32

    func testBOMlessUTF32DisplaysCorrectlyButRefusesWrites() throws {
        // "😀😀\n" is emoji-majority: only one of three units is in the BMP.
        // "😀😀!" has no whitespace either: the opposite UTF-32 order is invalid and
        // both UTF-16 readings hold U+0000, so the sole UTF-32 reading is shown.
        for text in ["A\n€ 😀\n", "😀😀\n", "😀😀!"] {
            for encoding in [String.Encoding.utf32LittleEndian, .utf32BigEndian] {
                let source = try XCTUnwrap(text.data(using: encoding))
                let document = try open(source)
                XCTAssertEqual(document.markdownText, text, "\(text) \(encoding)")
                XCTAssertEqual(
                    document.fileEncoding,
                    MarkdownFileEncoding(encoding: encoding, hasBOM: false, refusesWrites: true))
                try document.applyBlockEdit(startLine: 0, endLine: 1, text: "B")
                assertUndeterminedEncodingError { _ = try document.data(ofType: self.markdownType) }
            }
        }
    }

    func testDeclaredBOMlessUTF32IsWritable() throws {
        let source = try XCTUnwrap("😀😀\n".data(using: .utf32LittleEndian))
        let decoded = MarkdownFileEncoding.decode(source, declaredEncoding: .utf32LittleEndian)
        XCTAssertEqual(decoded.text, "😀😀\n")
        XCTAssertEqual(decoded.encoding, MarkdownFileEncoding(encoding: .utf32LittleEndian, hasBOM: false))
        XCTAssertEqual(try decoded.encoding.encode("B\n"), "B\n".data(using: .utf32LittleEndian))
    }

    // MARK: NUL-bearing data no encoding explains

    func testNULBearingUTF8IsShownButNeverSaved() throws {
        // Odd length: cannot be UTF-16/UTF-32. Valid UTF-8 with one NUL.
        let source = Data("ab\u{0}c\n".utf8)
        let document = try open(source)
        XCTAssertEqual(document.markdownText, "ab\u{0}c\n")
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: false, refusesWrites: true))
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edited")
        assertUndeterminedEncodingError { _ = try document.data(ofType: self.markdownType) }
    }

    func testBinaryLikeNULDataOpensLosslesslyButRefusesSaves() throws {
        // PNG signature + IHDR length/type: NULs, but no wide layout decodes cleanly.
        let source = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
        ])
        let decoded = MarkdownFileEncoding.decode(source)
        XCTAssertTrue(decoded.encoding.refusesWrites)
        XCTAssertFalse(decoded.encoding.hasBOM)
        XCTAssertFalse([.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian]
            .contains(decoded.encoding.encoding))
        // Lossless display: the same bytes come back in the chosen 8-bit encoding.
        XCTAssertEqual(decoded.text.data(using: decoded.encoding.encoding), source)
        assertUndeterminedEncodingError { _ = try decoded.encoding.encode(decoded.text) }
    }

    func testDataWithoutNULsIsUnaffected() {
        let decoded = MarkdownFileEncoding.decode(Data("# plain\n".utf8))
        XCTAssertEqual(decoded.encoding, .utf8)
        XCTAssertFalse(decoded.encoding.refusesWrites)
    }

    func testFileBackedSaveOfNULBearingFileFailsAndLeavesDiskUntouched() throws {
        let original = Data("ab\u{0}c\n".utf8)
        let url = try temporaryFile(original)
        let document = try openFile(url)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edited")

        let error = saveExpectingError(document, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertTrue(
            encodingError(in: error)?.localizedDescription.contains("couldn't be determined") == true,
            "\(String(describing: error))")
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertTrue(document.isDocumentEdited)
    }

    // MARK: NUL-free data that is also BOM-less wide text

    func testNULFreeUntaggedUTF16RefusesWrites() throws {
        // Codex round 4: UTF-16BE "日本語" is 65 E5 67 2C 8A 9E, invalid UTF-8 and
        // NUL-free. It used to open as writable Windows-1252 "eåg,Šž".
        for encoding in [String.Encoding.utf16BigEndian, .utf16LittleEndian] {
            let source = try XCTUnwrap("日本語".data(using: encoding))
            XCTAssertFalse(source.contains(0))
            let decoded = MarkdownFileEncoding.decode(source)
            XCTAssertTrue(decoded.encoding.refusesWrites, "\(encoding): \(decoded)")
            XCTAssertFalse(decoded.encoding.hasBOM)
            // Lossless display in the legacy reading.
            XCTAssertEqual(decoded.text.data(using: decoded.encoding.encoding), source)
            assertUndeterminedEncodingError { _ = try decoded.encoding.encode(decoded.text + "!") }
        }
        XCTAssertEqual(MarkdownFileEncoding.decode(Data([0x65, 0xE5, 0x67, 0x2C, 0x8A, 0x9E])).text, "eåg,Šž")

        // File-backed: the save fails and the bytes stay valid UTF-16.
        let original = Data([0x65, 0xE5, 0x67, 0x2C, 0x8A, 0x9E])
        let url = try temporaryFile(original)
        let document = try openFile(url)
        XCTAssertTrue(document.isSaveRefusedForEncoding)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: document.markdownText + "!")
        let error = saveExpectingError(document, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertNotNil(encodingError(in: error))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertTrue(document.isDocumentEdited)
    }

    func testMultiLineWindows1252StaysWritable() throws {
        // Even length, and also exact NUL-free UTF-16LE; the LF bytes rule wide out.
        let source = Data([0x63, 0x61, 0x66, 0xE9, 0x73, 0x0A, 0x6E, 0x6F, 0xEB, 0x6C, 0x73, 0x0A])
        XCTAssertEqual(source.count % 2, 0)
        XCTAssertNotNil(String(data: source, encoding: .utf16LittleEndian))
        let url = try temporaryFile(source)
        let document = try openFile(url)
        XCTAssertEqual(document.markdownText, "cafés\nnoëls\n")
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false))
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "crème €")
        save(document, to: url, operation: .autosaveInPlaceOperation)
        XCTAssertEqual(try Data(contentsOf: url), "crème €\nnoëls\n".data(using: .windowsCP1252))
        // CR-only line breaks count too.
        let classicMac = Data([0x63, 0x61, 0x66, 0xE9, 0x73, 0x0D])
        XCTAssertFalse(MarkdownFileEncoding.decode(classicMac).encoding.refusesWrites)
    }

    /// Accepted trade-off: a single-line, even-length legacy file without a line
    /// break has an exact NUL-free UTF-16 reading too, so it opens read-only.
    func testSingleLineEvenLengthWindows1252RefusesWrites() throws {
        let resume = Data([0x72, 0xE9, 0x73, 0x75, 0x6D, 0xE9])  // "résumé"
        let decoded = MarkdownFileEncoding.decode(resume)
        XCTAssertEqual(decoded.text, "résumé")
        XCTAssertEqual(
            decoded.encoding,
            MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false, refusesWrites: true))
        // Odd length cannot be UTF-16: stays writable.
        let cafes = MarkdownFileEncoding.decode(Data([0x63, 0x61, 0x66, 0xE9, 0x73]))  // "cafés"
        XCTAssertEqual(cafes.encoding, MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false))
        // A declaration is evidence: declared Windows-1252 stays writable.
        let declared = MarkdownFileEncoding.decode(resume, declaredEncoding: .windowsCP1252)
        XCTAssertEqual(declared.encoding, MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false))
    }

    // MARK: Save backstop (bytes must reopen as the same text)

    /// Codex round 4: declared Windows-1252 "ï»¿A" encodes as EF BB BF 41, which
    /// reopens as UTF-8 with a BOM, then "A".
    func testDeclaredWindows1252SaveThatWouldReopenAsUTF8BOMIsRefused() throws {
        let original = Data("x\n".utf8)
        let attribute = try XCTUnwrap(MarkdownFileEncoding.textEncodingAttributeValue(for: .windowsCP1252))
        for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
            let url = try temporaryFile(original)
            try setTextEncodingAttribute(attribute, on: url)
            let document = try openFile(url)
            XCTAssertEqual(
                document.fileEncoding, MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false))
            document.syncEditorText("ï»¿A")
            document.updateChangeCount(.changeDone)
            XCTAssertEqual("ï»¿A".data(using: .windowsCP1252), Data([0xEF, 0xBB, 0xBF, 0x41]))

            let error = saveFailing(document, to: url, operation: operation)
            assertUnrepresentable(error, in: .windowsCP1252)
            XCTAssertEqual(try Data(contentsOf: url), original, "operation \(operation.rawValue)")
            XCTAssertTrue(document.isDocumentEdited)
            XCTAssertEqual(document.markdownText, "ï»¿A", "the edit stays in memory")
        }
    }

    /// Codex round 4: declared UTF-16LE "扁", U+0000, "扁" is 41 62 00 00 41 62,
    /// which reopened as read-only UTF-8 "Ab", NUL, NUL, "Ab".
    func testDeclaredUTF16SaveContainingNULIsRefused() throws {
        let original = Data([0x41, 0x62])  // "扁"
        for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
            let url = try temporaryFile(original)
            try setTextEncodingAttribute("utf-16le;335544576", on: url)
            let document = try openFile(url)
            XCTAssertEqual(document.markdownText, "扁")
            document.syncEditorText("扁\u{0}扁")
            document.updateChangeCount(.changeDone)

            let error = saveFailing(document, to: url, operation: operation)
            assertUnrepresentable(error, in: .utf16LittleEndian)
            XCTAssertEqual(try Data(contentsOf: url), original, "operation \(operation.rawValue)")
            XCTAssertTrue(document.isDocumentEdited)
        }
    }

    /// Positive control: ordinary edits in every writable encoding still save,
    /// through explicit Save and autosave, and reopen unchanged and writable.
    func testOrdinaryEditsSaveInEveryWritableEncoding() throws {
        struct Fixture {
            let name: String
            let source: Data
            let declared: String.Encoding?
            let expected: MarkdownFileEncoding
            let edit: String
        }
        func withBOM(_ bom: [UInt8], _ encoding: String.Encoding) throws -> Data {
            Data(bom) + (try XCTUnwrap("# hi\nrest\n".data(using: encoding)))
        }
        let unicodeEdit = "héllo ✓ 😀"
        var fixtures = [
            Fixture(name: "UTF-8", source: Data("# hi\nrest\n".utf8), declared: nil,
                    expected: .utf8, edit: unicodeEdit),
            Fixture(name: "UTF-8 declared", source: Data("# hi\nrest\n".utf8), declared: .utf8,
                    expected: .utf8, edit: unicodeEdit),
            Fixture(name: "UTF-8 BOM", source: try withBOM([0xEF, 0xBB, 0xBF], .utf8), declared: nil,
                    expected: MarkdownFileEncoding(encoding: .utf8, hasBOM: true), edit: unicodeEdit),
            Fixture(name: "UTF-16LE BOM", source: try withBOM([0xFF, 0xFE], .utf16LittleEndian),
                    declared: nil, expected: MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: true),
                    edit: unicodeEdit),
            Fixture(name: "UTF-16BE BOM", source: try withBOM([0xFE, 0xFF], .utf16BigEndian),
                    declared: nil, expected: MarkdownFileEncoding(encoding: .utf16BigEndian, hasBOM: true),
                    edit: unicodeEdit),
            Fixture(name: "UTF-32LE BOM", source: try withBOM([0xFF, 0xFE, 0x00, 0x00], .utf32LittleEndian),
                    declared: nil, expected: MarkdownFileEncoding(encoding: .utf32LittleEndian, hasBOM: true),
                    edit: unicodeEdit),
            Fixture(name: "UTF-32BE BOM", source: try withBOM([0x00, 0x00, 0xFE, 0xFF], .utf32BigEndian),
                    declared: nil, expected: MarkdownFileEncoding(encoding: .utf32BigEndian, hasBOM: true),
                    edit: unicodeEdit),
            Fixture(name: "Windows-1252", source: Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x78, 0x0A]),
                    declared: nil, expected: MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false),
                    edit: "crème € “q”"),
            // Odd length: no competing wide reading, so its C1 control is no evidence.
            Fixture(name: "ISO Latin-1", source: Data([0x61, 0x81, 0xE9, 0x0A, 0x78, 0x79, 0x0A]),
                    declared: nil, expected: MarkdownFileEncoding(encoding: .isoLatin1, hasBOM: false),
                    edit: "crème"),
            Fixture(name: "Mac OS Roman", source: Data([0x63, 0x61, 0x66, 0x8E, 0x0A, 0x78, 0x0A]),
                    declared: .macOSRoman, expected: MarkdownFileEncoding(encoding: .macOSRoman, hasBOM: false),
                    edit: "crème"),
            Fixture(name: "Shift_JIS", source: try XCTUnwrap("日本語\nx\n".data(using: .shiftJIS)),
                    declared: .shiftJIS, expected: MarkdownFileEncoding(encoding: .shiftJIS, hasBOM: false),
                    edit: "東京"),
        ]
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian,
                         .utf32LittleEndian, .utf32BigEndian] {
            fixtures.append(Fixture(
                name: "declared \(encoding)", source: try XCTUnwrap("# hi\nrest\n".data(using: encoding)),
                declared: encoding, expected: MarkdownFileEncoding(encoding: encoding, hasBOM: false),
                edit: unicodeEdit))
        }

        for fixture in fixtures {
            for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
                let context = "\(fixture.name), operation \(operation.rawValue)"
                let url = try temporaryFile(fixture.source)
                if let declared = fixture.declared {
                    let value = try XCTUnwrap(MarkdownFileEncoding.textEncodingAttributeValue(for: declared))
                    try setTextEncodingAttribute(value, on: url)
                }
                let document = try openFile(url)
                XCTAssertEqual(document.fileEncoding, fixture.expected, context)
                XCTAssertFalse(document.isSaveRefusedForEncoding, context)
                try document.applyBlockEdit(startLine: 0, endLine: 1, text: fixture.edit)
                let expectedText = document.markdownText
                XCTAssertTrue(expectedText.hasPrefix(fixture.edit + "\n"), context)

                let settler = IdleSettlerStub()
                document.addWindowController(settler)
                save(document, to: url, operation: operation)
                document.removeWindowController(settler)

                let reopened = try openFile(url)
                XCTAssertEqual(reopened.markdownText, expectedText, context)
                XCTAssertEqual(reopened.fileEncoding, fixture.expected, context)
            }
        }
    }

    func testSaveRefusalSignalsForTheUI() throws {
        let refused = try open(Data([0x41, 0x00, 0x0A, 0x00]))
        XCTAssertTrue(refused.isSaveRefusedForEncoding)
        XCTAssertTrue(refused.saveRefusalExplanation.contains("couldn't be determined"))
        XCTAssertTrue(refused.saveRefusalExplanation.contains("UTF-8"))
        XCTAssertFalse(try open(Data("# hi\n".utf8)).isSaveRefusedForEncoding)
        XCTAssertFalse(makeTestDocument().isSaveRefusedForEncoding)
    }

    // MARK: Unrepresentable edit through the real save path

    func testExplicitSaveOfUnrepresentableEditFailsAndKeepsDiskAndDirtyState() throws {
        let original = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])  // "café\n" in Windows-1252
        let url = try temporaryFile(original)
        let document = try openFile(url)
        XCTAssertEqual(document.fileEncoding.encoding, .windowsCP1252)
        let settler = IdleSettlerStub()
        document.addWindowController(settler)
        defer { document.removeWindowController(settler) }
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "café 😀")

        let error = saveExpectingError(document, to: url, operation: .saveOperation)
        XCTAssertEqual(settler.settleCalls, 1, "the explicit save settled first")
        assertUnrepresentable(error)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertTrue(document.isDocumentEdited)
        XCTAssertEqual(document.markdownText, "café 😀\n", "the edit stays in memory")
    }

    func testAutosaveOfUnrepresentableEditFailsAndKeepsDiskAndDirtyState() throws {
        let original = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])
        let url = try temporaryFile(original)
        let document = try openFile(url)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "café 😀")

        let error = saveExpectingError(document, to: url, operation: .autosaveInPlaceOperation)
        assertUnrepresentable(error)
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertTrue(document.isDocumentEdited)
    }

    // MARK: Legacy encoders that substitute look-alike characters

    func testShiftJISRejectsTextThatWouldNotRoundTrip() throws {
        let sjis = MarkdownFileEncoding(encoding: .shiftJIS, hasBOM: false)
        // WAVE DASH U+301C converts to 81 60, which decodes as FULLWIDTH TILDE U+FF5E.
        XCTAssertThrowsError(try sjis.encode("hello\u{301C}")) { error in
            let nsError = error as NSError
            XCTAssertEqual(nsError.code, NSFileWriteInapplicableStringEncodingError)
            XCTAssertEqual(
                nsError.userInfo[NSStringEncodingErrorKey] as? UInt, String.Encoding.shiftJIS.rawValue)
        }
        // The character those bytes really decode to saves fine.
        let tilde = try sjis.encode("hello\u{FF5E}")
        XCTAssertEqual(String(data: tilde, encoding: .shiftJIS), "hello\u{FF5E}")
        XCTAssertEqual(try sjis.encode("日本語\n"), "日本語\n".data(using: .shiftJIS))
    }

    func testDecomposedTextSavesInLegacyEncodings() throws {
        // "e" + COMBINING ACUTE (as pasted from an NFD source) is composed to "é" by
        // the legacy converters; that is the same text, so the save succeeds.
        let decomposed = "cafe\u{301}\n"
        let fixtures: [(String.Encoding, UInt8)] = [
            (.windowsCP1252, 0xE9), (.isoLatin1, 0xE9), (.macOSRoman, 0x8E),
        ]
        for (encoding, eAcute) in fixtures {
            let fileEncoding = MarkdownFileEncoding(encoding: encoding, hasBOM: false)
            XCTAssertEqual(
                try fileEncoding.encode(decomposed), Data([0x63, 0x61, 0x66, eAcute, 0x0A]), "\(encoding)")
        }

        // Document level: a Windows-1252 file accepts the decomposed edit.
        let document = try open(Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x80, 0x0A]))  // "café\n€\n"
        XCTAssertEqual(document.fileEncoding.encoding, .windowsCP1252)
        try document.applyBlockEdit(startLine: 1, endLine: 2, text: "cafe\u{301}")
        XCTAssertEqual(
            try document.data(ofType: markdownType), Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x63, 0x61, 0x66, 0xE9, 0x0A]))
    }

    func testShiftJISDeclaredFileRefusesSubstitutingSave() throws {
        let original = Data("hello\n".utf8)
        for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
            let url = try temporaryFile(original)
            try setTextEncodingAttribute("shift_jis;1056", on: url)
            let document = try openFile(url)
            XCTAssertEqual(document.fileEncoding, MarkdownFileEncoding(encoding: .shiftJIS, hasBOM: false))
            try document.applyBlockEdit(startLine: 0, endLine: 1, text: "hello\u{301C}")

            let settler = IdleSettlerStub()
            document.addWindowController(settler)
            let error = saveExpectingError(document, to: url, operation: operation)
            document.removeWindowController(settler)
            assertUnrepresentable(error, in: .shiftJIS)
            XCTAssertEqual(try Data(contentsOf: url), original, "operation \(operation.rawValue)")
            XCTAssertTrue(document.isDocumentEdited)
            XCTAssertEqual(document.markdownText, "hello\u{301C}\n")
        }
    }

    // MARK: Helpers

    /// Explicit saves settle the web editor first; this stand-in answers `.idle`
    /// synchronously (nothing open, nothing in flight).
    private final class IdleSettlerStub: NSWindowController, WebEditSettling {
        private(set) var settleCalls = 0
        func settleWebEdits(_ completion: @escaping (SettleEditsCallResult) -> Void) {
            settleCalls += 1
            completion(.settled(.idle))
        }
    }

    private func setTextEncodingAttribute(_ value: String, on url: URL) throws {
        let bytes = Array(value.utf8)
        let status = url.withUnsafeFileSystemRepresentation { path in
            setxattr(path!, MarkdownFileEncoding.textEncodingAttributeName, bytes, bytes.count, 0, 0)
        }
        XCTAssertEqual(status, 0, "setxattr errno \(errno)")
    }

    /// The raw `com.apple.TextEncoding` value of the file at `url`, if any.
    private func textEncodingAttribute(of url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { path -> String? in
            let size = getxattr(path!, MarkdownFileEncoding.textEncodingAttributeName, nil, 0, 0, 0)
            guard size > 0 else { return nil }
            var buffer = [UInt8](repeating: 0, count: size)
            let read = getxattr(path!, MarkdownFileEncoding.textEncodingAttributeName, &buffer, size, 0, 0)
            guard read > 0 else { return nil }
            return String(bytes: buffer.prefix(read), encoding: .utf8)
        }
    }

    private func save(
        _ document: MarkdownDocument, to url: URL, operation: NSDocument.SaveOperationType,
        line: UInt = #line
    ) {
        let done = expectation(description: "save completes")
        document.save(to: url, ofType: markdownType, for: operation) { error in
            XCTAssertNil(error, line: line)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    private func temporaryFile(_ data: Data) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocumentEncodingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("doc.md")
        try data.write(to: url)
        return url
    }

    /// `saveExpectingError` with an idle settler attached for the duration, as
    /// explicit saves settle the web editor first.
    private func saveFailing(
        _ document: MarkdownDocument, to url: URL, operation: NSDocument.SaveOperationType
    ) -> NSError? {
        let settler = IdleSettlerStub()
        document.addWindowController(settler)
        defer { document.removeWindowController(settler) }
        return saveExpectingError(document, to: url, operation: operation)
    }

    private func saveExpectingError(
        _ document: MarkdownDocument, to url: URL, operation: NSDocument.SaveOperationType
    ) -> NSError? {
        var result: NSError?
        let done = expectation(description: "save completes")
        document.save(to: url, ofType: markdownType, for: operation) { error in
            result = error as NSError?
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertNotNil(result, "the save must fail")
        return result
    }

    /// NSDocument wraps the `data(ofType:)` error in its own of the same code;
    /// return the innermost encoding error (the one `MarkdownFileEncoding` threw).
    private func encodingError(in error: NSError?) -> NSError? {
        var current = error
        var found: NSError?
        while let candidate = current {
            if candidate.domain == NSCocoaErrorDomain,
               candidate.code == NSFileWriteInapplicableStringEncodingError {
                found = candidate
            }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return found
    }

    private func assertUnrepresentable(
        _ error: NSError?, in encoding: String.Encoding = .windowsCP1252, line: UInt = #line
    ) {
        let encodingError = encodingError(in: error)
        XCTAssertNotNil(encodingError, "\(String(describing: error))", line: line)
        XCTAssertEqual(
            encodingError?.userInfo[NSStringEncodingErrorKey] as? UInt, encoding.rawValue, line: line)
        XCTAssertTrue(
            encodingError?.localizedDescription.contains("original text encoding") == true,
            "\(String(describing: encodingError))", line: line)
    }

    private func assertUndeterminedEncodingError(
        line: UInt = #line, _ body: () throws -> Void
    ) {
        XCTAssertThrowsError(try body(), line: line) { error in
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, NSCocoaErrorDomain, line: line)
            XCTAssertEqual(nsError.code, NSFileWriteInapplicableStringEncodingError, line: line)
            XCTAssertTrue(nsError.localizedDescription.contains("couldn't be determined"), line: line)
        }
    }

    // MARK: Declaration that the file system will not store

    /// A save whose bytes need their declaration to reopen correctly fails, before
    /// the original is replaced, when the volume refuses the attribute.
    func testSaveFailsWhenARequiredDeclarationCannotBeRecorded() throws {
        let original = try XCTUnwrap("crème\n".data(using: .macOSRoman))
        for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
            let url = try temporaryFile(original)
            try setTextEncodingAttribute("macintosh;0", on: url)
            let document = try openFile(url)
            XCTAssertEqual(document.fileEncoding.encoding, .macOSRoman)
            document.declarationWriterForTesting = { _, _ in false }
            document.syncEditorText("crème brûlée\n")
            document.updateChangeCount(.changeDone)

            let error = saveFailing(document, to: url, operation: operation)
            let inner = encodingError(in: error)
            XCTAssertNotNil(inner, "\(String(describing: error))")
            XCTAssertTrue(
                (inner?.localizedFailureReason ?? "").contains("can't record which text encoding"),
                "\(String(describing: inner))")
            XCTAssertEqual(try Data(contentsOf: url), original, "operation \(operation.rawValue)")
            XCTAssertEqual(textEncodingAttribute(of: url), "macintosh;0")
            XCTAssertTrue(document.isDocumentEdited)
            XCTAssertEqual(document.markdownText, "crème brûlée\n")
        }
    }

    /// Declared UTF-8 reopens identically without its declaration, so a volume
    /// that refuses the attribute does not fail the save.
    func testDeclaredUTF8SavesWhenTheDeclarationCannotBeRecorded() throws {
        for operation in [NSDocument.SaveOperationType.saveOperation, .autosaveInPlaceOperation] {
            let url = try temporaryFile(Data("crème\n".utf8))
            try setTextEncodingAttribute("utf-8;134217984", on: url)
            let document = try openFile(url)
            document.declarationWriterForTesting = { _, _ in false }
            document.syncEditorText("crème brûlée\n")
            document.updateChangeCount(.changeDone)
            let settler = IdleSettlerStub()
            document.addWindowController(settler)
            save(document, to: url, operation: operation)
            document.removeWindowController(settler)
            XCTAssertEqual(try Data(contentsOf: url), Data("crème brûlée\n".utf8))
        }
    }

    /// Codex round 5: an accidental UTF-8 BOM prefix on untagged UTF-16LE, and
    /// untagged UTF-16BE whose UTF-8 reading holds control characters, open
    /// read-only; ordinary UTF-8 (with or without a BOM) stays writable.
    func testUndeclaredReadingsWithControlsThatAreAlsoWideTextRefuseWrites() throws {
        let bomPrefixed = MarkdownFileEncoding.decode(Data([0xEF, 0xBB, 0xBF, 0x00, 0x61, 0x00]))
        XCTAssertEqual(
            bomPrefixed.encoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: true, refusesWrites: true))
        // UTF-16LE "\u{BBEF}\u{BF}# Title\n": the UTF-8 BOM, then NUL-laden text.
        let heading = Data([0xEF, 0xBB, 0xBF, 0x00])
            + (try XCTUnwrap("# Title\n".data(using: .utf16LittleEndian)))
        let headingReading = MarkdownFileEncoding.decode(heading)
        XCTAssertTrue(headingReading.encoding.refusesWrites)
        XCTAssertThrowsError(try headingReading.encoding.encode(headingReading.text + "!"))

        let moonBE = MarkdownFileEncoding.decode(Data([0x66, 0x0E, 0x67, 0x08]))  // UTF-16BE "明月"
        XCTAssertEqual(moonBE.encoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: false, refusesWrites: true))
        XCTAssertThrowsError(try moonBE.encoding.encode(moonBE.text + "!"))

        // Ordinary text, even length, still writable.
        for text in ["ab", "# hi\n", "tab\there\n", "\u{0C}page\n"] {
            let plain = MarkdownFileEncoding.decode(Data(text.utf8))
            XCTAssertEqual(plain.encoding, .utf8, text)
            let bom = MarkdownFileEncoding.decode(Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8))
            XCTAssertEqual(bom.encoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: true), text)
        }
        // Codex round 6: a declaration that gives no usable reading does not lift
        // the ambiguity check (six bytes cannot be UTF-32BE).
        let staleDeclared = MarkdownFileEncoding.decode(
            Data([0xEF, 0xBB, 0xBF, 0x00, 0x61, 0x00]), declaredEncoding: .utf32BigEndian)
        XCTAssertTrue(staleDeclared.encoding.refusesWrites)
        XCTAssertThrowsError(try staleDeclared.encoding.encode(staleDeclared.text + "!"))

        // Codex round 6: a legacy reading with a control character is ambiguous even
        // with a line-feed byte: UTF-16BE "明語上" is 66 0E 8A 9E 4E 0A.
        let legacy = MarkdownFileEncoding.decode(Data([0x66, 0x0E, 0x8A, 0x9E, 0x4E, 0x0A]))
        XCTAssertTrue(legacy.encoding.refusesWrites, "\(legacy.encoding)")
        XCTAssertThrowsError(try legacy.encoding.encode(legacy.text + "!"))
        // Ordinary multi-line Windows-1252 stays writable.
        let cp1252 = try XCTUnwrap("café\nnaïve\n".data(using: .windowsCP1252))
        XCTAssertEqual(
            MarkdownFileEncoding.decode(cp1252).encoding,
            MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false))

        // Codex round 7: a stale ASCII declaration is no evidence for a BOM; C1
        // controls are not text; a competing wide reading may hold U+0000.
        let asciiTagged = MarkdownFileEncoding.decode(
            Data([0xEF, 0xBB, 0xBF, 0x00, 0x61, 0x00]), declaredEncoding: .ascii)
        XCTAssertTrue(asciiTagged.encoding.refusesWrites)
        // Codex round 9: a matching UTF-8 tag does not lift the accidental-BOM
        // check; a BOM signature that does not decode contradicts any declaration.
        let utf8Tagged = MarkdownFileEncoding.decode(
            Data([0xEF, 0xBB, 0xBF, 0x00, 0x61, 0x00]), declaredEncoding: .utf8)
        XCTAssertTrue(utf8Tagged.encoding.refusesWrites)
        XCTAssertThrowsError(try utf8Tagged.encoding.encode(utf8Tagged.text + "!"))
        let utf8BOMTagged = MarkdownFileEncoding.decode(
            Data([0xEF, 0xBB, 0xBF]) + Data("# hi\n".utf8), declaredEncoding: .utf8)
        XCTAssertEqual(utf8BOMTagged.encoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: true))
        for (bytes, tag): ([UInt8], String.Encoding) in [([0xFF, 0xFE, 0x00, 0xD8], .utf16BigEndian),
                                                         ([0xFE, 0xFF, 0xD8, 0x00], .utf16LittleEndian)] {
            let reading = MarkdownFileEncoding.decode(Data(bytes), declaredEncoding: tag)
            XCTAssertTrue(reading.encoding.refusesWrites, "\(bytes)")
            XCTAssertThrowsError(try reading.encoding.encode(reading.text + "!"), "\(bytes)")
        }
        let utf16BOMTagged = MarkdownFileEncoding.decode(
            Data([0xFF, 0xFE]) + (try XCTUnwrap("# hi\n".data(using: .utf16LittleEndian))),
            declaredEncoding: .utf16LittleEndian)
        XCTAssertEqual(
            utf16BOMTagged.encoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: true))

        // Codex round 11: a malformed BOM reaching the byte decoders is read-only.
        let malformed = MarkdownFileEncoding.decode(Data([0xFF, 0xFE, 0x0A, 0xD8]))
        XCTAssertTrue(malformed.encoding.refusesWrites, "\(malformed.encoding)")

        // Codex round 8: a stale ASCII tag on non-ASCII bytes falls back to detection.
        let staleASCII = MarkdownFileEncoding.decode(Data([0xC2, 0x9B]), declaredEncoding: .ascii)
        XCTAssertTrue(staleASCII.encoding.refusesWrites)
        XCTAssertThrowsError(try staleASCII.encoding.encode(staleASCII.text + "!"))
        let asciiPlain = MarkdownFileEncoding.decode(Data("# hi\n".utf8), declaredEncoding: .ascii)
        XCTAssertEqual(asciiPlain.encoding, .utf8)
        let asciiBOM = MarkdownFileEncoding.decode(
            Data([0xEF, 0xBB, 0xBF]) + Data("# hi\n".utf8), declaredEncoding: .ascii)
        XCTAssertEqual(asciiBOM.encoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: true))
        for bytes: [UInt8] in [[0xC2, 0x9B], [0x81, 0x0A], [0xEF, 0xBB, 0xBF, 0x00, 0x61, 0x00, 0x00, 0x00]] {
            let reading = MarkdownFileEncoding.decode(Data(bytes))
            XCTAssertTrue(reading.encoding.refusesWrites, "\(bytes) \(reading.encoding)")
            XCTAssertThrowsError(try reading.encoding.encode(reading.text + "!"), "\(bytes)")
        }

        // Codex round 10: a UTF-16/32 BOM reading holding controls is ambiguous when
        // another Unicode encoding also reads the bytes exactly (FF FE 00 00 is
        // both the UTF-32LE and the UTF-16LE mark). A fitting declaration of the
        // BOM's own encoding, without U+0000, confirms it.
        for (bytes, tag): ([UInt8], String.Encoding?) in [
            ([0xFF, 0xFE, 0x00, 0x00, 0x1B, 0x00, 0x00, 0x00], nil),
            ([0xFF, 0xFE, 0x00, 0x00, 0x1B, 0x00, 0x00, 0x00], .utf16LittleEndian),
            ([0xFF, 0xFE, 0x0F, 0x00, 0x41, 0x00, 0x00, 0x00], nil),
            ([0xFF, 0xFE, 0x0F, 0x00, 0x41, 0x00, 0x00, 0x00], .utf16LittleEndian),
            ([0xFE, 0xFF, 0x00, 0x01], nil),
            ([0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x01], nil),
        ] {
            let reading = MarkdownFileEncoding.decode(Data(bytes), declaredEncoding: tag)
            XCTAssertTrue(reading.encoding.refusesWrites, "\(bytes) \(String(describing: tag))")
            XCTAssertThrowsError(try reading.encoding.encode(reading.text + "!"), "\(bytes)")
        }
        // UTF-16 with a BOM and terminal escapes: shown correctly; saveable when its
        // declaration names that encoding, read-only without one (the bytes also
        // read as BOM-less UTF-16 in the other byte order).
        let ansi = "Log: \u{1B}[32mok\u{1B}[0m\n"
        for (bom, encoding) in [([UInt8]([0xFF, 0xFE]), String.Encoding.utf16LittleEndian),
                                ([0xFE, 0xFF], .utf16BigEndian)] {
            let data = Data(bom) + (try XCTUnwrap(ansi.data(using: encoding)))
            let undeclared = MarkdownFileEncoding.decode(data)
            XCTAssertEqual(undeclared.text, ansi)
            XCTAssertEqual(undeclared.encoding.encoding, encoding)
            XCTAssertTrue(undeclared.encoding.refusesWrites)
            let declared = MarkdownFileEncoding.decode(data, declaredEncoding: encoding)
            XCTAssertEqual(declared.text, ansi)
            XCTAssertEqual(declared.encoding, MarkdownFileEncoding(encoding: encoding, hasBOM: true))
            XCTAssertNoThrow(try declared.encoding.encode(ansi + "!"))
        }

        // Control characters without a competing wide reading stay writable (odd length).
        let odd = MarkdownFileEncoding.decode(Data([0x61, 0x1B, 0x62]))
        XCTAssertEqual(odd.encoding, .utf8)
    }

}
