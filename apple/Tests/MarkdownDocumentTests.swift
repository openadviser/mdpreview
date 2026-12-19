//
//  MarkdownDocumentTests.swift
//  mdpreview — Tests
//
//  M1b document-layer semantics: lossless encoding detection + same-encoding write
//  (UTF-8 BOM, UTF-16/32 BOM, Windows-1252 fallback, unrepresentable-save failure),
//  CRLF preservation across load→edit→save, applyBlockEdit revision/undo/dirty-state
//  behaviour, and file-based revert. Headless — no window controllers are made.
//

import XCTest

final class MarkdownDocumentTests: XCTestCase {

    private let markdownType = "net.daringfireball.markdown"

    private func makeDocument(reading text: String, bom: Bool = false) throws -> MarkdownDocument {
        var data = Data(text.utf8)
        if bom { data = Data([0xEF, 0xBB, 0xBF]) + data }
        let document = makeTestDocument()
        try document.read(from: data, ofType: markdownType)
        return document
    }

    // MARK: Read / write round-trip

    func testSourceEditChangingOnlyUnicodeNormalizationIsSaved() throws {
        let document = try makeDocument(reading: "café\n")
        let revision = document.documentRevision
        let decomposed = "cafe\u{301}\n"
        document.syncEditorText(decomposed)
        document.syncEditorText(decomposed)
        XCTAssertEqual(document.documentRevision, revision + 1)
        XCTAssertEqual(try document.data(ofType: markdownType), Data(decomposed.utf8))
    }

    func testRoundTripLF() throws {
        let document = try makeDocument(reading: "# Title\n\nbody\n")
        XCTAssertEqual(document.markdownText, "# Title\n\nbody\n")
        XCTAssertEqual(try document.data(ofType: markdownType), Data("# Title\n\nbody\n".utf8))
    }

    func testUTF8BOMHiddenFromTextButPreservedOnSave() throws {
        let document = try makeDocument(reading: "hello\n", bom: true)
        XCTAssertEqual(document.markdownText, "hello\n")
        XCTAssertEqual(document.fileEncoding, MarkdownFileEncoding(encoding: .utf8, hasBOM: true))
        XCTAssertEqual(
            try document.data(ofType: markdownType), Data([0xEF, 0xBB, 0xBF]) + Data("hello\n".utf8))
    }

    func testCRLFPreservedThroughLoadEditSave() throws {
        let document = try makeDocument(reading: "a\r\nb\r\n", bom: true)
        XCTAssertEqual(document.lineEnding, .crlf)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "x\ny")
        XCTAssertEqual(
            try document.data(ofType: markdownType),
            Data([0xEF, 0xBB, 0xBF]) + Data("x\r\ny\r\nb\r\n".utf8))
    }

    func testUTF8WithoutBOMRoundTripsByteIdentically() throws {
        let source = Data("# Café ✓ 😀\r\nline\r\n".utf8)
        let document = makeTestDocument()
        try document.read(from: source, ofType: markdownType)
        XCTAssertEqual(document.fileEncoding, .utf8)
        XCTAssertEqual(try document.data(ofType: markdownType), source)
    }

    // MARK: Non-UTF-8 encodings (lossless detect + same-encoding save)

    func testUTF16LEWithBOMRoundTripsAndKeepsEncodingAfterEdit() throws {
        let text = "# Grüße ✓\r\nzwei 😀\r\n"
        let bom = Data([0xFF, 0xFE])
        let source = bom + text.data(using: .utf16LittleEndian)!
        let document = makeTestDocument()
        try document.read(from: source, ofType: markdownType)

        XCTAssertEqual(document.markdownText, text)
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: true))
        XCTAssertEqual(try document.data(ofType: markdownType), source)  // byte-identical

        try document.applyBlockEdit(startLine: 1, endLine: 2, text: "drei")
        XCTAssertEqual(
            try document.data(ofType: markdownType),
            bom + "# Grüße ✓\r\ndrei\r\n".data(using: .utf16LittleEndian)!)
    }

    func testUTF16BEAndUTF32BOMsAreDetected() throws {
        let text = "ä\n"
        let cases: [(bom: [UInt8], encoding: String.Encoding)] = [
            ([0xFE, 0xFF], .utf16BigEndian),
            ([0xFF, 0xFE, 0x00, 0x00], .utf32LittleEndian),
            ([0x00, 0x00, 0xFE, 0xFF], .utf32BigEndian),
        ]
        for (bom, encoding) in cases {
            let source = Data(bom) + text.data(using: encoding)!
            let decoded = MarkdownFileEncoding.decode(source)
            XCTAssertEqual(decoded.text, text, "\(encoding)")
            XCTAssertEqual(decoded.encoding, MarkdownFileEncoding(encoding: encoding, hasBOM: true))
            XCTAssertEqual(try decoded.encoding.encode(decoded.text), source, "\(encoding)")
        }
    }

    func testUTF16LEStartingWithNULIsNotMistakenForUTF32() throws {
        // FF FE 00 00 is also the UTF-32 LE BOM; the 6-byte body fails that round
        // trip, so detection falls through to UTF-16 LE. Its text holds U+0000 and
        // the bytes also read as BOM-less UTF-16 BE, so it is shown, not saveable.
        let source = Data([0xFF, 0xFE, 0x00, 0x00, 0x61, 0x00])
        let decoded = MarkdownFileEncoding.decode(source)
        XCTAssertEqual(decoded.text, "\u{0}a")
        XCTAssertEqual(
            decoded.encoding,
            MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: true, refusesWrites: true))
        // A matching declaration does not confirm a reading holding U+0000.
        XCTAssertTrue(
            MarkdownFileEncoding.decode(source, declaredEncoding: .utf16LittleEndian).encoding.refusesWrites)
    }

    func testWindows1252RoundTripsWithoutReplacementCharacters() throws {
        // "Café – “quoted” €5\r\n" in Windows-1252: invalid as UTF-8, no BOM.
        let source = Data([
            0x43, 0x61, 0x66, 0xE9, 0x20, 0x96, 0x20, 0x93, 0x71, 0x75, 0x6F, 0x74, 0x65, 0x64,
            0x94, 0x20, 0x80, 0x35, 0x0D, 0x0A,
        ])
        let document = makeTestDocument()
        try document.read(from: source, ofType: markdownType)

        XCTAssertEqual(document.markdownText, "Café – “quoted” €5\r\n")
        XCTAssertFalse(document.markdownText.contains("\u{FFFD}"))
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false))
        XCTAssertEqual(try document.data(ofType: markdownType), source)  // byte-identical

        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "Crème brûlée")
        XCTAssertEqual(
            try document.data(ofType: markdownType),
            Data([0x43, 0x72, 0xE8, 0x6D, 0x65, 0x20, 0x62, 0x72, 0xFB, 0x6C, 0xE9, 0x65, 0x0D, 0x0A]))
    }

    func testBytesUndefinedInWindows1252FallBackToLatin1Losslessly() throws {
        // 0x81 is unassigned in Windows-1252; ISO Latin-1 maps every byte. Odd
        // length: no competing UTF-16 reading (an even-length file whose Latin-1
        // reading holds the C1 control U+0081 is ambiguous and opens read-only).
        XCTAssertTrue(MarkdownFileEncoding.decode(Data([0x61, 0x81, 0xE9, 0x0A])).encoding.refusesWrites)
        let source = Data([0x61, 0x81, 0xE9, 0x0A, 0x0A])
        let document = makeTestDocument()
        try document.read(from: source, ofType: markdownType)
        XCTAssertEqual(document.fileEncoding, MarkdownFileEncoding(encoding: .isoLatin1, hasBOM: false))
        XCTAssertFalse(document.markdownText.contains("\u{FFFD}"))
        XCTAssertEqual(try document.data(ofType: markdownType), source)
    }

    func testSavingUnrepresentableCharacterFailsWithEncodingError() throws {
        let source = Data([0x63, 0x61, 0x66, 0xE9, 0x0A])  // "café\n" in Windows-1252
        let document = makeTestDocument()
        try document.read(from: source, ofType: markdownType)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "café 😀")

        XCTAssertThrowsError(try document.data(ofType: markdownType)) { error in
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, NSCocoaErrorDomain)
            XCTAssertEqual(nsError.code, NSFileWriteInapplicableStringEncodingError)
            XCTAssertTrue(
                nsError.localizedDescription.contains(String.localizedName(of: .windowsCP1252)),
                nsError.localizedDescription)
            XCTAssertEqual(
                nsError.userInfo[NSStringEncodingErrorKey] as? UInt,
                String.Encoding.windowsCP1252.rawValue)
        }
        // The edit stays in memory (nothing lost); removing the character saves.
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "café")
        XCTAssertEqual(try document.data(ofType: markdownType), source)
    }

    func testRevertRedetectsEncodingFromDisk() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarkdownDocumentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("doc.md")
        try Data("plain\n".utf8).write(to: fileURL)

        let document = cleanUpAtTeardown(try MarkdownDocument(contentsOf: fileURL, ofType: markdownType))
        XCTAssertEqual(document.fileEncoding, .utf8)

        let external = Data([0xFF, 0xFE]) + "ünï\n".data(using: .utf16LittleEndian)!
        try external.write(to: fileURL)
        try document.revert(toContentsOf: fileURL, ofType: markdownType)

        XCTAssertEqual(document.markdownText, "ünï\n")
        XCTAssertEqual(
            document.fileEncoding, MarkdownFileEncoding(encoding: .utf16LittleEndian, hasBOM: true))
        XCTAssertEqual(try document.data(ofType: markdownType), external)
    }

    // MARK: applyBlockEdit + revision + undo

    func testApplyBlockEditUpdatesTextAndBumpsRevision() throws {
        let document = try makeDocument(reading: "a\nb\n")
        let revisionAfterRead = document.documentRevision
        XCTAssertGreaterThan(revisionAfterRead, 0)  // read is a mutation

        try document.applyBlockEdit(startLine: 1, endLine: 2, text: "B")
        XCTAssertEqual(document.markdownText, "a\nB\n")
        XCTAssertEqual(document.documentRevision, revisionAfterRead + 1)
    }

    func testApplyBlockEditMarksDocumentEdited() throws {
        let document = try makeDocument(reading: "a\nb\n")
        XCTAssertFalse(document.isDocumentEdited)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "A")
        XCTAssertTrue(document.isDocumentEdited)
    }

    func testUndoRestoresTextAndStillIncrementsRevision() throws {
        let document = try makeDocument(reading: "a\nb\n")
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "A")
        let revisionAfterEdit = document.documentRevision
        let undoManager = try XCTUnwrap(document.undoManager)
        XCTAssertTrue(undoManager.canUndo)

        undoManager.undo()
        XCTAssertEqual(document.markdownText, "a\nb\n")
        // Undo is a mutation: the revision keeps increasing (staleness key stays monotonic).
        XCTAssertEqual(document.documentRevision, revisionAfterEdit + 1)

        XCTAssertTrue(undoManager.canRedo)
        undoManager.redo()
        XCTAssertEqual(document.markdownText, "A\nb\n")
        XCTAssertEqual(document.documentRevision, revisionAfterEdit + 2)
    }

    func testEachBlockEditIsOneCoarseUndoAction() throws {
        let document = try makeDocument(reading: "a\nb\nc\n")
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "A")
        try document.applyBlockEdit(startLine: 2, endLine: 3, text: "C")
        let undoManager = try XCTUnwrap(document.undoManager)

        undoManager.undo()
        XCTAssertEqual(document.markdownText, "A\nb\nc\n")  // only the second edit undone
        undoManager.undo()
        XCTAssertEqual(document.markdownText, "a\nb\nc\n")
    }

    func testInvalidBlockEditThrowsWithoutMutating() throws {
        let document = try makeDocument(reading: "a\nb\n")
        let revision = document.documentRevision
        XCTAssertThrowsError(
            try document.applyBlockEdit(startLine: 0, endLine: 5, text: "X")
        ) { error in
            XCTAssertEqual(
                error as? MarkdownTextBuffer.EditError,
                .rangeOutOfBounds(startLine: 0, endLine: 5, lineCount: 2))
        }
        XCTAssertEqual(document.markdownText, "a\nb\n")
        XCTAssertEqual(document.documentRevision, revision)
        XCTAssertEqual(document.undoManager?.canUndo, false)
        XCTAssertFalse(document.isDocumentEdited)
    }

    // MARK: Change-count correctness across save/undo/redo

    func testSaveEditUndoReturnsDocumentToUnedited() throws {
        // save → edit → undo: the content is back at the saved state, so
        // isDocumentEdited MUST return to false (a double-counted .changeDone or a
        // mis-typed redo count desyncs this).
        let document = try makeDocument(reading: "a\nb\n")
        document.updateChangeCount(.changeCleared)  // what a successful save does
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "A")
        XCTAssertTrue(document.isDocumentEdited)

        document.undoManager?.undo()
        XCTAssertEqual(document.markdownText, "a\nb\n")
        XCTAssertFalse(document.isDocumentEdited)
    }

    func testEditSaveUndoRedoReturnsToSavedState() throws {
        // The redo-count regression: edit → save → undo → redo. After redo the content
        // equals the SAVED content, so isDocumentEdited must be false — the old
        // explicit `.changeDone` stamped during redo (instead of the automatic
        // `.changeRedone`) left the document permanently dirty here.
        let document = try makeDocument(reading: "a\nb\n")
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "A")
        document.updateChangeCount(.changeCleared)  // save the EDITED state
        XCTAssertFalse(document.isDocumentEdited)

        document.undoManager?.undo()
        XCTAssertEqual(document.markdownText, "a\nb\n")
        XCTAssertTrue(document.isDocumentEdited)  // differs from the saved state

        document.undoManager?.redo()
        XCTAssertEqual(document.markdownText, "A\nb\n")
        XCTAssertFalse(document.isDocumentEdited)  // back AT the saved state
    }

    func testRedoAfterUndoMarksDocumentEditedAgain() throws {
        // Unsaved document: edit → undo (clean) → redo must re-dirty via the
        // automatic .changeRedone increment.
        let document = try makeDocument(reading: "a\nb\n")
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "A")
        document.undoManager?.undo()
        XCTAssertFalse(document.isDocumentEdited)
        document.undoManager?.redo()
        XCTAssertTrue(document.isDocumentEdited)
    }

    // MARK: Save boundary closes the typing undo group

    /// Headless stand-in for DocumentWindowController's typing-group ownership:
    /// it mirrors the production sequence with the DOCUMENT's own undo manager —
    /// open an explicit group on the first keystroke (groupsByEvent = false),
    /// register a typing undo inside it, hold the buffer rebuild pending (raw-editor
    /// debounce), and close-with-flush at every coalescing boundary.
    private final class TypingBurstControllerStub: NSWindowController, TypingUndoGroupOwner {
        private(set) var saveBoundaryCloses = 0
        private var groupOpen = false
        private var pendingEditorText: String?
        private var markdownDocument: MarkdownDocument? { document as? MarkdownDocument }

        func beginTypingBurst(pendingEditorText: String) {
            guard let doc = markdownDocument, let undoManager = doc.undoManager else { return }
            self.pendingEditorText = pendingEditorText
            if !groupOpen {
                undoManager.beginUndoGrouping()
                groupOpen = true
            }
            undoManager.registerUndo(withTarget: doc) { _ in } // typing registration stand-in
        }

        func closeTypingUndoGroupAtSaveBoundary() {
            saveBoundaryCloses += 1
            closeTypingUndoGroup()
        }

        /// The ~1 s typing-pause boundary in production.
        func idleClose() { closeTypingUndoGroup() }

        private func closeTypingUndoGroup() {
            // Every coalescing boundary is a buffer-sync boundary.
            if let text = pendingEditorText {
                pendingEditorText = nil
                markdownDocument?.syncEditorText(text)
            }
            guard groupOpen else { return }
            groupOpen = false
            markdownDocument?.undoManager?.endUndoGrouping()
        }
    }

    func testSaveDuringTypingBurstClosesGroupFlushesAndStaysCleanAfterIdleClose() throws {
        // Save-during-burst → idle-close, in the headless model. Production-AppKit
        // expectation (documented in MarkdownDocument.data(ofType:)): the group
        // close fires NSDocument's automatic .changeDone DURING the save, where
        // the save's .changeCleared absorbs it; the idle close that lands AFTER
        // the save must be a no-op, so the just-saved document stays clean.
        let document = try makeDocument(reading: "draft\n")
        let controller = TypingBurstControllerStub(window: nil)
        document.addWindowController(controller)
        defer { document.removeWindowController(controller) }

        controller.beginTypingBurst(pendingEditorText: "draft edited\n")
        let revisionBeforeSave = document.documentRevision

        // Cmd+S mid-burst: data(ofType:) must close the group FIRST — the close
        // flushes the debounced text — THEN read the buffer: the saved bytes
        // carry the burst.
        let data = try document.data(ofType: markdownType)
        XCTAssertEqual(data, Data("draft edited\n".utf8))
        XCTAssertEqual(controller.saveBoundaryCloses, 1)
        XCTAssertEqual(document.documentRevision, revisionBeforeSave + 1) // one flush
        document.updateChangeCount(.changeCleared) // what a successful save does

        // The typing-idle boundary fires after the save: the group is already
        // closed, so nothing may re-dirty the document or unbalance the grouping.
        controller.idleClose()
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(document.undoManager?.groupingLevel, 0)
        XCTAssertEqual(document.markdownText, "draft edited\n")
    }

    func testSaveWithNoOpenTypingGroupIsAPlainBufferRead() throws {
        // The save-boundary hook is a no-op without a burst: no flush, no
        // grouping change, no dirty flag.
        let document = try makeDocument(reading: "steady\n")
        let controller = TypingBurstControllerStub(window: nil)
        document.addWindowController(controller)
        defer { document.removeWindowController(controller) }

        let revision = document.documentRevision
        XCTAssertEqual(try document.data(ofType: markdownType), Data("steady\n".utf8))
        XCTAssertEqual(controller.saveBoundaryCloses, 1) // hook ran…
        XCTAssertEqual(document.documentRevision, revision) // …but nothing to flush
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(document.undoManager?.groupingLevel, 0)
    }

    // MARK: Revert (external change seam)

    func testRevertReloadsFromDiskClearsDirtyAndUndo() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MarkdownDocumentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("doc.md")
        try Data("one\ntwo\n".utf8).write(to: fileURL)

        let document = cleanUpAtTeardown(try MarkdownDocument(contentsOf: fileURL, ofType: markdownType))
        XCTAssertEqual(document.markdownText, "one\ntwo\n")
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "ONE")
        XCTAssertTrue(document.isDocumentEdited)

        try Data("external\n".utf8).write(to: fileURL)
        try document.revert(toContentsOf: fileURL, ofType: markdownType)

        XCTAssertEqual(document.markdownText, "external\n")
        XCTAssertFalse(document.isDocumentEdited)
        XCTAssertEqual(document.undoManager?.canUndo, false)
    }
}
