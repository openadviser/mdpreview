//
//  SaveSettlePolicyTests.swift
//  mdpreview — Tests
//
//  Locks the N3 settle-before-save decision core: which save operations settle
//  (autosave carve-out), what each settle outcome means (proceed vs wait on a
//  specific editId — every in-flight phase, pending(.applying) included, needs that
//  edit's verdict; a failed settle call fails the command; timeout FAILS the save,
//  it never writes pre-edit bytes on an explicit ⌘S), per-save tokens (a late
//  reply to a timed-out save never releases the next one; an overlapping save
//  fails without writing), what
//  each terminal VERDICT means (applied / duplicate write; rejected / failed fail
//  the save or Duplicate — the buffer never received the edit), the one-slot
//  terminal mailbox that survives the ordering hazard (didApplyEdit landing BEFORE
//  settleEdits resolves), the recent-terminal ring that survives the WIDER hazard
//  (didApplyEdit landing before the save even armed), and Duplicate's single
//  deadline / exactly-once completion.
//

import XCTest

final class SaveSettlePolicyTests: XCTestCase {

    private let editA = "edit-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let editB = "edit-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    // MARK: Which operations settle (autosave carve-out)

    func testExplicitSaveOperationsRequireSettle() {
        XCTAssertTrue(SaveSettlePolicy.requiresSettle(.saveOperation))
        XCTAssertTrue(SaveSettlePolicy.requiresSettle(.saveAsOperation))
        XCTAssertTrue(SaveSettlePolicy.requiresSettle(.saveToOperation))
    }

    func testAutosaveOperationsAreCarvedOut() {
        // Autosaves write buffer-canonical bytes (today's behavior) and must never
        // block on — or be FAILED by — the web layer.
        XCTAssertFalse(SaveSettlePolicy.requiresSettle(.autosaveInPlaceOperation))
        XCTAssertFalse(SaveSettlePolicy.requiresSettle(.autosaveElsewhereOperation))
        XCTAssertFalse(SaveSettlePolicy.requiresSettle(.autosaveAsOperation))
    }

    // MARK: Settle outcome → save decision

    func testIdleAndCancelledProceed() {
        XCTAssertEqual(SaveSettlePolicy.decision(for: .idle), .proceed)
        XCTAssertEqual(SaveSettlePolicy.decision(for: .cancelled), .proceed)
    }

    func testUnavailableProceedsPermissively() {
        // Bundle drift: an old bundle has no ghost/commit machinery — there is
        // nothing in flight the buffer could be missing, so the save proceeds.
        XCTAssertEqual(SaveSettlePolicy.decision(for: .unavailable), .proceed)
    }

    func testPostedAndPendingCommittingWaitOnThatEditId() {
        XCTAssertEqual(
            SaveSettlePolicy.decision(for: .posted(editId: editA)),
            .awaitEdit(editId: editA))
        // A commit ALREADY in flight when settle was called — same wait,
        // but ONLY while committing (didApplyEdit has not run yet).
        XCTAssertEqual(
            SaveSettlePolicy.decision(for: .pending(editId: editB, phase: .committing)),
            .awaitEdit(editId: editB))
    }

    func testPendingApplyingNeedsThatEditsVerdict() {
        // The viewer reports 'applying' for ANY push received during a commit (an
        // independent undo or revert included), so it does not prove the edit
        // reached the buffer: the command needs editA's verdict (ring or wait).
        XCTAssertEqual(
            SaveSettlePolicy.decision(for: .pending(editId: editA, phase: .applying)),
            .awaitEdit(editId: editA))
    }

    func testCallResultMapping() {
        XCTAssertEqual(SaveSettlePolicy.decision(for: SettleEditsCallResult.settled(.idle)), .proceed)
        XCTAssertEqual(
            SaveSettlePolicy.decision(for: SettleEditsCallResult.settled(.unavailable)), .proceed)
        XCTAssertEqual(
            SaveSettlePolicy.decision(for: SettleEditsCallResult.settled(.posted(editId: editA))),
            .awaitEdit(editId: editA))
        XCTAssertEqual(SaveSettlePolicy.decision(for: SettleEditsCallResult.callFailed), .callFailed)
    }

    // MARK: Terminal verdict → may the command write?

    func testOnlyVerdictsWhoseBufferHoldsTheEditProceed() {
        XCTAssertTrue(SaveSettlePolicy.proceeds(after: .applied))
        XCTAssertTrue(SaveSettlePolicy.proceeds(after: .duplicate))
        XCTAssertFalse(SaveSettlePolicy.proceeds(after: .rejected))
        XCTAssertFalse(SaveSettlePolicy.proceeds(after: .failed))
    }

    func testVerdictRingKeepsVerdictsAndEvictsOldest() {
        var ring = EditTerminalVerdictRing(capacity: 2)
        ring.record(editA, verdict: .rejected)
        ring.record(editB, verdict: .applied)
        XCTAssertEqual(ring.verdict(for: editA), .rejected)
        XCTAssertEqual(ring.verdict(for: editB), .applied)
        ring.record("edit-cccccccccccccccccccccccccccccccc", verdict: .failed)
        XCTAssertNil(ring.verdict(for: editA))
        XCTAssertEqual(ring.verdict(for: editB), .applied)
    }

    func testALaterRejectionOfAnAppliedEditDoesNotHideIt() {
        // A replayed/forged copy of an applied edit is rejected, but the buffer
        // still holds the original: the id stays "applied".
        var ring = EditTerminalVerdictRing()
        ring.record(editA, verdict: .applied)
        ring.record(editA, verdict: .rejected)
        XCTAssertEqual(ring.verdict(for: editA), .applied)
        ring.record(editB, verdict: .rejected)
        ring.record(editB, verdict: .duplicate)
        XCTAssertEqual(ring.verdict(for: editB), .duplicate)
    }

    // MARK: EditTerminalMailbox (unkeyed-waiter-first + one slot)

    func testBindThenTerminalReleasesWithItsVerdict() {
        // Normal ordering: settleEdits resolves first, the verdict lands after.
        for verdict in [EditTerminalVerdict.applied, .duplicate, .rejected, .failed] {
            var mailbox = EditTerminalMailbox()
            XCTAssertNil(mailbox.bind(editId: editA))  // nothing recorded yet
            XCTAssertEqual(mailbox.recordTerminal(editId: editA, verdict: verdict), verdict)
        }
    }

    func testEarlyTerminalThenBindReleasesImmediatelyWithItsVerdict() {
        // The ordering hazard: didApplyEdit's verdict lands BEFORE settleEdits
        // resolves. The early event is recorded, and bind reports it.
        for verdict in [EditTerminalVerdict.applied, .duplicate, .rejected, .failed] {
            var mailbox = EditTerminalMailbox()
            XCTAssertNil(mailbox.recordTerminal(editId: editA, verdict: verdict)) // unkeyed
            XCTAssertEqual(mailbox.bind(editId: editA), verdict)                  // …bind sees it
        }
    }

    func testForeignTerminalNeverReleasesABoundWaiter() {
        var mailbox = EditTerminalMailbox()
        XCTAssertNil(mailbox.bind(editId: editA))
        XCTAssertNil(mailbox.recordTerminal(editId: editB, verdict: .applied)) // wrong edit
        XCTAssertEqual(mailbox.recordTerminal(editId: editA, verdict: .applied), .applied)
    }

    func testEarlyForeignTerminalDoesNotSatisfyBind() {
        var mailbox = EditTerminalMailbox()
        XCTAssertNil(mailbox.recordTerminal(editId: editB, verdict: .applied))
        XCTAssertNil(mailbox.bind(editId: editA))  // recorded slot holds B, not A
    }

    func testOneSlotIsLastWriteWins() {
        // Two early terminals: the slot keeps the MOST RECENT (the settle-bound edit
        // is always the latest commit). Binding the older id therefore waits (and
        // the bounded timeout fails the save — safe, never silent pre-edit bytes).
        var mailbox = EditTerminalMailbox()
        XCTAssertNil(mailbox.recordTerminal(editId: editA, verdict: .applied))
        XCTAssertNil(mailbox.recordTerminal(editId: editB, verdict: .rejected))
        XCTAssertNil(mailbox.bind(editId: editA))
        XCTAssertEqual(mailbox.lastTerminalEditId, editB)
        XCTAssertEqual(mailbox.lastTerminalVerdict, .rejected)
    }

    func testRebindTracksTheLatestBinding() {
        var mailbox = EditTerminalMailbox()
        XCTAssertNil(mailbox.bind(editId: editA))
        XCTAssertNil(mailbox.bind(editId: editB))
        XCTAssertNil(mailbox.recordTerminal(editId: editA, verdict: .applied))
        XCTAssertEqual(mailbox.recordTerminal(editId: editB, verdict: .applied), .applied)
    }

    // MARK: Save-override wiring (headless MarkdownDocument + settler stub)

    /// Headless stand-in for DocumentWindowController's WebEditSettling seam: it
    /// captures the settle completion so tests control resolution ORDER (the whole
    /// point of the mailbox).
    private final class SettlingControllerStub: NSWindowController, WebEditSettling {
        private(set) var settleCalls = 0
        private(set) var pendingCompletion: ((SettleEditsCallResult) -> Void)?

        func settleWebEdits(_ completion: @escaping (SettleEditsCallResult) -> Void) {
            settleCalls += 1
            pendingCompletion = completion
        }

        func resolve(_ outcome: SettleEditsOutcome) {
            deliver(.settled(outcome))
        }

        /// The settle call to the live editor failed (JS exception / WebKit error).
        func failCall() {
            deliver(.callFailed)
        }

        private func deliver(_ result: SettleEditsCallResult) {
            let completion = pendingCompletion
            pendingCompletion = nil
            completion?(result)
        }
    }

    /// Keeps EVERY settle completion (one per invocation) so a test can deliver
    /// an earlier invocation's reply late, or deliver a reply twice.
    private final class MultiReplySettlerStub: NSWindowController, WebEditSettling {
        private(set) var completions: [(SettleEditsCallResult) -> Void] = []

        func settleWebEdits(_ completion: @escaping (SettleEditsCallResult) -> Void) {
            completions.append(completion)
        }

        func resolve(at index: Int, _ outcome: SettleEditsOutcome) {
            completions[index](.settled(outcome))
        }
    }

    private func makeDocument(text: String, settler: NSWindowController) throws -> MarkdownDocument {
        let document = makeTestDocument()
        try document.read(from: Data(text.utf8), ofType: "net.daringfireball.markdown")
        document.addWindowController(settler)
        return document
    }

    func testSaveActionSettlesBeforeStartingAppKitSaveActivity() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "before\n", settler: settler)
        // Stop at a failed settle so no Save panel opens in the hostless suite.
        document.save(nil)
        XCTAssertEqual(settler.settleCalls, 1)
        settler.failCall()
        XCTAssertNil(document.fileURL)
        XCTAssertEqual(document.markdownText, "before\n")
    }

    private final class CloseDelegate: NSObject {
        var answers: [Bool] = []
        var context: UnsafeMutableRawPointer?
        var didAnswer: (() -> Void)?

        @objc func document(_ document: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) {
            answers.append(shouldClose)
            context = contextInfo
            didAnswer?()
        }
    }

    func testCloseChecksForAnOpenBlockEvenOnACleanDocument() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "before\n", settler: settler)
        let delegate = CloseDelegate()
        let context = UnsafeMutableRawPointer(bitPattern: 42)
        document.canClose(withDelegate: delegate, shouldClose: #selector(CloseDelegate.document),
                          contextInfo: context)
        XCTAssertEqual(settler.settleCalls, 1)
        XCTAssertTrue(delegate.answers.isEmpty)
        settler.resolve(.pending(editId: editA, phase: .applying))
        XCTAssertTrue(delegate.answers.isEmpty)
        document.noteEditReachedTerminalState(editId: editA, verdict: .rejected)
        XCTAssertEqual(delegate.answers, [false])
        XCTAssertEqual(delegate.context, context)
    }

    func testCloseWaitsForVerdictAndThenDefersToAppKit() throws {
        // Model a previously applied and saved block. Only a clean document
        // can exercise AppKit's close callback without a host app or save UI.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "saved\n", settler: settler)
        let delegate = CloseDelegate()
        let answered = expectation(description: "AppKit completed the close check")
        delegate.didAnswer = { answered.fulfill() }
        document.canClose(withDelegate: delegate, shouldClose: #selector(CloseDelegate.document),
                          contextInfo: nil)
        XCTAssertEqual(settler.settleCalls, 1)
        settler.resolve(.posted(editId: editA))
        XCTAssertTrue(delegate.answers.isEmpty)
        document.noteEditReachedTerminalState(editId: editA, verdict: .duplicate)
        wait(for: [answered], timeout: 5)
        XCTAssertEqual(delegate.answers, [true])
    }

    func testCloseTimeoutVetoesOnceEvenIfAReplyArrivesLate() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "before\n", settler: settler)
        let delegate = CloseDelegate()
        let denied = expectation(description: "close cancelled")
        delegate.didAnswer = { denied.fulfill() }
        document.canClose(withDelegate: delegate, shouldClose: #selector(CloseDelegate.document),
                          contextInfo: nil)
        wait(for: [denied], timeout: MarkdownDocument.saveSettleTimeout + 3)
        settler.resolve(.idle)
        XCTAssertEqual(delegate.answers, [false])
    }

    private func temporarySaveURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-savetests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name, isDirectory: false)
    }

    private func createParentDirectory(for url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    func testIdleSettleProceedsToWriteBytes() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "# hello\n", settler: settler)
        let url = temporarySaveURL("idle.md")
        try createParentDirectory(for: url)

        let saved = expectation(description: "save completes")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveToOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        XCTAssertEqual(settler.settleCalls, 1)
        settler.resolve(.idle)
        wait(for: [saved], timeout: 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# hello\n")
    }

    func testPostedThenTerminalVerdictReleasesTheSave() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "waiting\n", settler: settler)
        let url = temporarySaveURL("posted.md")
        try createParentDirectory(for: url)

        let saved = expectation(description: "save completes after terminal verdict")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveToOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        settler.resolve(.posted(editId: editA))
        // The save is parked on editA; a foreign verdict must not release it.
        document.noteEditReachedTerminalState(editId: editB, verdict: .applied)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        wait(for: [saved], timeout: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testEarlyTerminalBeforeSettleResolutionReleasesTheSave() throws {
        // The ordering hazard end-to-end: the editApplied verdict lands
        // BEFORE settleEdits resolves — the armed mailbox records it, and binding
        // the editId at resolution releases the save immediately.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "early\n", settler: settler)
        let url = temporarySaveURL("early.md")
        try createParentDirectory(for: url)

        let saved = expectation(description: "save completes despite inverted ordering")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveToOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)         // EARLY terminal
        settler.resolve(.pending(editId: editA, phase: .committing)) // resolves late
        wait(for: [saved], timeout: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testTerminalBeforeSaveIsSatisfiedByTheRecentTerminalRing() throws {
        // The verdict fired BEFORE the save even started (mailbox
        // not yet armed — the old guard dropped the event entirely), then the web
        // cycle reports the commit still pending(.committing). The recent-terminal
        // ring — fed regardless of mailbox state — releases the save immediately
        // instead of false-timing-out.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "ring\n", settler: settler)
        let url = temporarySaveURL("ring.md")
        try createParentDirectory(for: url)

        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)  // before ANY save
        let saved = expectation(description: "save proceeds via the ring")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        settler.resolve(.pending(editId: editA, phase: .committing))
        wait(for: [saved], timeout: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testPendingApplyingWithoutAVerdictWaitsThenFails() throws {
        // pending(.applying) with no recorded verdict for that editId (e.g. the
        // push was an unrelated undo): the save waits for the verdict and, when
        // none comes, fails on the deadline without writing.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "applying\n", settler: settler)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "dirty")
        let url = temporarySaveURL("applying.md")
        try createParentDirectory(for: url)

        var completions = 0
        let failed = expectation(description: "save fails on the deadline")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveOperation) { error in
            completions += 1
            XCTAssertEqual((error as NSError?)?.code, 1)
            failed.fulfill()
        }
        settler.resolve(.pending(editId: editA, phase: .applying))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(completions, 0, "parked, not proceeding")
        wait(for: [failed], timeout: MarkdownDocument.saveSettleTimeout + 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(document.isDocumentEdited)
    }

    func testPendingApplyingWithAnAppliedVerdictProceeds() throws {
        // Verdict already in the ring (the usual case): write at once.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "applying\n", settler: settler)
        let url = temporarySaveURL("applying-applied.md")
        try createParentDirectory(for: url)

        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        let saved = expectation(description: "save proceeds on the applied verdict")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        settler.resolve(.pending(editId: editA, phase: .applying))
        wait(for: [saved], timeout: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testPendingApplyingIsReleasedByALaterVerdict() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "applying\n", settler: settler)
        let url = temporarySaveURL("applying-later.md")
        try createParentDirectory(for: url)

        let saved = expectation(description: "save proceeds once editA is applied")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        settler.resolve(.pending(editId: editA, phase: .applying))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        wait(for: [saved], timeout: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Failed settle call vs. no live editor

    func testFailedSettleCallFailsTheSaveWithoutWriting() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "base\n", settler: settler)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edited")
        let url = temporarySaveURL("call-failed.md")
        try createParentDirectory(for: url)

        let failed = expectation(description: "save fails")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            let error = error as NSError?
            XCTAssertEqual(error?.domain, "com.openadviser.mdpreview.document")
            XCTAssertEqual(error?.code, 5)
            XCTAssertNotNil(error?.localizedRecoverySuggestion)
            failed.fulfill()
        }
        settler.failCall()
        wait(for: [failed], timeout: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(document.isDocumentEdited)
    }

    func testFailedSettleCallRefusesTheDuplicate() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "copy\n", settler: settler)
        document.duplicateExecutorForTesting = { _ in XCTFail("must not copy") }
        var errors: [Int] = []
        document.duplicateFailurePresenterForTesting = { errors.append($0.code) }

        document.duplicate(nil)
        settler.failCall()
        XCTAssertEqual(errors, [6])
    }

    func testNoLiveEditorStillProceeds() throws {
        // `.unavailable` (no web editor / bundle drift) keeps the permissive path.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "no editor\n", settler: settler)
        let url = temporarySaveURL("unavailable.md")
        try createParentDirectory(for: url)

        let saved = expectation(description: "save proceeds")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        settler.resolve(.unavailable)
        wait(for: [saved], timeout: 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "no editor\n")

        var copies = 0
        document.duplicateExecutorForTesting = { _ in copies += 1 }
        document.duplicateFailurePresenterForTesting = { _ in XCTFail("no failure expected") }
        document.duplicate(nil)
        settler.resolve(.unavailable)
        XCTAssertEqual(copies, 1)
    }

    // MARK: Per-save token

    func testLateReplyFromATimedOutSaveDoesNotReleaseTheNextOne() throws {
        // Save A times out with its settle reply withheld; Save B is then parked on
        // its own edit. A's late .idle must not write on B's behalf.
        let settler = MultiReplySettlerStub()
        let document = try makeDocument(text: "base\n", settler: settler)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edited")
        let url = temporarySaveURL("retry.md")
        try createParentDirectory(for: url)

        let firstFailed = expectation(description: "save A times out")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            XCTAssertEqual((error as NSError?)?.code, 1)
            firstFailed.fulfill()
        }
        wait(for: [firstFailed], timeout: MarkdownDocument.saveSettleTimeout + 3)

        var secondResults: [Error?] = []
        let secondDone = expectation(description: "save B completes")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            secondResults.append(error)
            secondDone.fulfill()
        }
        XCTAssertEqual(settler.completions.count, 2)

        settler.resolve(at: 0, .idle)  // A's late reply
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(secondResults.isEmpty, "A's reply must not complete B")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        settler.resolve(at: 1, .posted(editId: editB))  // B's own reply: parked
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        document.noteEditReachedTerminalState(editId: editB, verdict: .applied)
        wait(for: [secondDone], timeout: 5)
        XCTAssertEqual(secondResults.count, 1)
        XCTAssertNil(secondResults.first ?? nil)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "edited\n")

        settler.resolve(at: 0, .idle)  // still nothing more
        settler.resolve(at: 1, .idle)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(secondResults.count, 1)
    }

    func testOverlappingExplicitSaveFailsWithoutWriting() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "base\n", settler: settler)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edited")
        let url = temporarySaveURL("overlap.md")
        try createParentDirectory(for: url)

        let firstSaved = expectation(description: "first save completes")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            XCTAssertNil(error)
            firstSaved.fulfill()
        }
        var overlapError: NSError?
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            overlapError = error as NSError?
        }
        XCTAssertEqual(overlapError?.domain, "com.openadviser.mdpreview.document")
        XCTAssertEqual(overlapError?.code, 7, "fails at once")
        XCTAssertEqual(settler.settleCalls, 1, "the overlap never settles or writes")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        settler.resolve(.posted(editId: editA))
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        wait(for: [firstSaved], timeout: 5)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "edited\n")
    }

    func testOverlappingExplicitSaveFailsEvenAfterTheControllerIsRemoved() throws {
        // Save A parks; its window controller then goes away. Save B must still be
        // rejected as overlapping, not take the no-controller write path.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "base\n", settler: settler)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edited")
        let url = temporarySaveURL("overlap-no-controller.md")
        try createParentDirectory(for: url)

        var firstResults: [Error?] = []
        let firstDone = expectation(description: "save A completes")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            firstResults.append(error)
            firstDone.fulfill()
        }
        XCTAssertEqual(settler.settleCalls, 1)
        document.removeWindowController(settler)
        XCTAssertTrue(document.windowControllers.isEmpty)

        var overlapError: NSError?
        var overlapCalls = 0
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            overlapCalls += 1
            overlapError = error as NSError?
        }
        XCTAssertEqual(overlapCalls, 1, "fails at once")
        XCTAssertEqual(overlapError?.domain, "com.openadviser.mdpreview.document")
        XCTAssertEqual(overlapError?.code, 7)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "B wrote nothing")
        XCTAssertEqual(settler.settleCalls, 1)

        // A still completes on its own verdict.
        settler.resolve(.posted(editId: editA))
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        wait(for: [firstDone], timeout: 5)
        XCTAssertEqual(firstResults.count, 1)
        XCTAssertNil(firstResults.first ?? nil)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "edited\n")
        XCTAssertEqual(overlapCalls, 1)
    }

    func testForeignRingEntryDoesNotReleaseTheSave() throws {
        // A DIFFERENT edit's old verdict in the ring must not satisfy a save bound
        // to editA — only editA's own terminal (or the timeout) resolves it.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "foreign\n", settler: settler)
        let url = temporarySaveURL("foreign-ring.md")
        try createParentDirectory(for: url)

        document.noteEditReachedTerminalState(editId: editB, verdict: .applied)  // foreign, pre-save
        let saved = expectation(description: "save waits for editA, not editB")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        settler.resolve(.posted(editId: editA))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        wait(for: [saved], timeout: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testTimeoutFailsTheSaveAndNeverWrites() throws {
        // The terminal verdict never arrives → the save FAILS with a
        // recoverable error; pre-edit bytes are NEVER written on an explicit save.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "never settled\n", settler: settler)
        let url = temporarySaveURL("timeout.md")
        try createParentDirectory(for: url)

        let failed = expectation(description: "save fails on timeout")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .saveOperation) { error in
            XCTAssertNotNil(error)
            failed.fulfill()
        }
        settler.resolve(.posted(editId: editA))  // …and no terminal verdict ever comes
        wait(for: [failed], timeout: MarkdownDocument.saveSettleTimeout + 3)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    // MARK: Settle-before-duplicate

    func testDuplicateWithIdleSettleDuplicatesImmediately() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "copy me\n", settler: settler)
        let duplicated = expectation(description: "duplicate runs")
        document.duplicateExecutorForTesting = { _ in duplicated.fulfill() }
        document.duplicateFailurePresenterForTesting = { _ in XCTFail("no failure expected") }

        document.duplicate(nil)
        XCTAssertEqual(settler.settleCalls, 1)
        settler.resolve(.idle)
        wait(for: [duplicated], timeout: 5)
    }

    func testDuplicateWaitsForThePostedEditsTerminalVerdict() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "copy me\n", settler: settler)
        var duplicateCount = 0
        let duplicated = expectation(description: "duplicate runs after the verdict")
        document.duplicateExecutorForTesting = { _ in
            duplicateCount += 1
            duplicated.fulfill()
        }
        document.duplicateFailurePresenterForTesting = { _ in XCTFail("no failure expected") }

        document.duplicate(nil)
        settler.resolve(.posted(editId: editA))
        // A foreign verdict must not release the parked duplicate.
        document.noteEditReachedTerminalState(editId: editB, verdict: .applied)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(duplicateCount, 0)
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        wait(for: [duplicated], timeout: 5)
        XCTAssertEqual(duplicateCount, 1)
    }

    func testDuplicateTimeoutRefusesTheCopy() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "never settled\n", settler: settler)
        document.duplicateExecutorForTesting = { _ in XCTFail("must not duplicate stale text") }
        let failed = expectation(description: "duplicate reports a failure")
        document.duplicateFailurePresenterForTesting = { error in
            XCTAssertEqual(error.code, 2)
            failed.fulfill()
        }

        document.duplicate(nil)
        settler.resolve(.posted(editId: editA))  // no terminal verdict ever comes
        wait(for: [failed], timeout: MarkdownDocument.saveSettleTimeout + 3)
    }

    func testDuplicateDeadlineIsArmedBeforeTheSettleReply() throws {
        // The settle reply itself never arrives: the single deadline (armed before
        // the web layer was asked) still refuses the copy, and a reply that
        // arrives after the timeout does nothing.
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "stalled\n", settler: settler)
        document.duplicateExecutorForTesting = { _ in XCTFail("must not duplicate after a timeout") }
        var failures: [NSError] = []
        let failed = expectation(description: "duplicate times out without a settle reply")
        document.duplicateFailurePresenterForTesting = { error in
            failures.append(error)
            failed.fulfill()
        }

        document.duplicate(nil)
        XCTAssertEqual(settler.settleCalls, 1)
        wait(for: [failed], timeout: MarkdownDocument.saveSettleTimeout + 3)
        XCTAssertEqual(failures.map(\.code), [2])

        settler.resolve(.idle)  // late reply after the deadline: ignored
        document.noteEditReachedTerminalState(editId: editA, verdict: .applied)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(failures.count, 1)
    }

    func testLateReplyFromATimedOutDuplicateDoesNotResolveTheNextOne() throws {
        // Duplicate #1 times out with its settle reply withheld; Duplicate #2 is
        // then parked. #1's late reply must not copy on #2's behalf.
        let settler = MultiReplySettlerStub()
        let document = try makeDocument(text: "retry\n", settler: settler)
        var copies = 0
        document.duplicateExecutorForTesting = { _ in copies += 1 }
        let firstFailed = expectation(description: "first duplicate times out")
        var failures = 0
        document.duplicateFailurePresenterForTesting = { _ in
            failures += 1
            if failures == 1 { firstFailed.fulfill() }
        }

        document.duplicate(nil)
        wait(for: [firstFailed], timeout: MarkdownDocument.saveSettleTimeout + 3)
        document.duplicate(nil)  // retry: allowed once the first completed
        XCTAssertEqual(settler.completions.count, 2)

        settler.resolve(at: 0, .idle)  // the FIRST invocation's late reply
        XCTAssertEqual(copies, 0)
        settler.resolve(at: 1, .idle)  // the second invocation's own reply
        XCTAssertEqual(copies, 1)
        settler.resolve(at: 1, .idle)  // a duplicated reply: still one copy
        XCTAssertEqual(copies, 1)
    }

    func testSecondDuplicateWhilePendingIsRefused() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "twice\n", settler: settler)
        var copies = 0
        document.duplicateExecutorForTesting = { _ in copies += 1 }
        document.duplicateFailurePresenterForTesting = { _ in XCTFail("no failure expected") }
        var refusals = 0
        document.duplicateRefusalForTesting = { refusals += 1 }

        document.duplicate(nil)
        document.duplicate(nil)  // rapid second ⇧⌘S while the first is parked
        XCTAssertEqual(settler.settleCalls, 1)
        XCTAssertEqual(refusals, 1)
        settler.resolve(.idle)
        XCTAssertEqual(copies, 1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(copies, 1)
    }

    func testDuplicateRefusesTheCopyWhenTheEditWasNotApplied() throws {
        for verdict in [EditTerminalVerdict.rejected, .failed] {
            // Parked first, verdict later.
            try assertDuplicate(verdict: verdict, verdictBeforeSettle: false, copies: false)
            // Verdict already in the ring when the settle reply binds.
            try assertDuplicate(verdict: verdict, verdictBeforeSettle: true, copies: false)
        }
    }

    func testDuplicateCopiesWhenTheEditIsInTheBuffer() throws {
        for verdict in [EditTerminalVerdict.applied, .duplicate] {
            try assertDuplicate(verdict: verdict, verdictBeforeSettle: false, copies: true)
            try assertDuplicate(verdict: verdict, verdictBeforeSettle: true, copies: true)
        }
    }

    func testDuplicateDuringApplyingChecksTheRecordedVerdict() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "applying\n", settler: settler)
        var copies = 0
        var errors: [Int] = []
        document.duplicateExecutorForTesting = { _ in copies += 1 }
        document.duplicateFailurePresenterForTesting = { errors.append($0.code) }

        document.noteEditReachedTerminalState(editId: editA, verdict: .rejected)
        document.duplicate(nil)
        settler.resolve(.pending(editId: editA, phase: .applying))
        XCTAssertEqual(copies, 0)
        XCTAssertEqual(errors, [4])

        document.duplicate(nil)  // no verdict recorded for editB: waits for it
        settler.resolve(.pending(editId: editB, phase: .applying))
        XCTAssertEqual(copies, 0)
        document.noteEditReachedTerminalState(editId: editB, verdict: .applied)
        XCTAssertEqual(copies, 1)
        XCTAssertEqual(errors, [4])
    }

    private func assertDuplicate(
        verdict: EditTerminalVerdict, verdictBeforeSettle: Bool, copies expectCopy: Bool,
        line: UInt = #line
    ) throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "copy\n", settler: settler)
        var copies = 0
        var errors: [NSError] = []
        document.duplicateExecutorForTesting = { _ in copies += 1 }
        document.duplicateFailurePresenterForTesting = { errors.append($0) }

        if verdictBeforeSettle {
            document.noteEditReachedTerminalState(editId: editA, verdict: verdict)
        }
        document.duplicate(nil)
        settler.resolve(.posted(editId: editA))
        if !verdictBeforeSettle {
            XCTAssertEqual(copies + errors.count, 0, "parked until the verdict", line: line)
            document.noteEditReachedTerminalState(editId: editA, verdict: verdict)
        }
        XCTAssertEqual(copies, expectCopy ? 1 : 0, "\(verdict)", line: line)
        XCTAssertEqual(errors.map(\.code), expectCopy ? [] : [4], "\(verdict)", line: line)
    }

    // MARK: Verdict-gated explicit save

    func testRejectedOrFailedVerdictFailsTheSaveAndKeepsTheDocumentDirty() throws {
        for verdict in [EditTerminalVerdict.rejected, .failed] {
            for order in VerdictOrder.allCases {
                try assertSave(verdict: verdict, order: order, writes: false)
            }
        }
    }

    func testAppliedOrDuplicateVerdictLetsTheSaveWrite() throws {
        for verdict in [EditTerminalVerdict.applied, .duplicate] {
            for order in VerdictOrder.allCases {
                try assertSave(verdict: verdict, order: order, writes: true)
            }
        }
    }

    func testPendingApplyingWithARejectedVerdictFailsTheSave() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "applying\n", settler: settler)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "dirty")
        let url = temporarySaveURL("applying-rejected.md")
        try createParentDirectory(for: url)

        document.noteEditReachedTerminalState(editId: editA, verdict: .rejected)
        let failed = expectation(description: "save fails")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            XCTAssertEqual((error as NSError?)?.code, 3)
            failed.fulfill()
        }
        settler.resolve(.pending(editId: editA, phase: .applying))
        wait(for: [failed], timeout: 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(document.isDocumentEdited)
    }

    private enum VerdictOrder: CaseIterable {
        /// Settle resolves, then the verdict releases the parked save.
        case afterBind
        /// The verdict lands while the save is armed but before settle resolves.
        case earlyInMailbox
        /// The verdict landed before the save started (recent-terminal ring).
        case beforeSave
    }

    private func assertSave(
        verdict: EditTerminalVerdict, order: VerdictOrder, writes: Bool, line: UInt = #line
    ) throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "base\n", settler: settler)
        try document.applyBlockEdit(startLine: 0, endLine: 1, text: "edited")
        XCTAssertTrue(document.isDocumentEdited, line: line)
        let url = temporarySaveURL("verdict.md")
        try createParentDirectory(for: url)

        if order == .beforeSave {
            document.noteEditReachedTerminalState(editId: editA, verdict: verdict)
        }
        var result: Error??
        let done = expectation(description: "save resolves")
        document.save(to: url, ofType: "net.daringfireball.markdown", for: .saveOperation) { error in
            result = .some(error)
            done.fulfill()
        }
        if order == .earlyInMailbox {
            document.noteEditReachedTerminalState(editId: editA, verdict: verdict)
        }
        settler.resolve(.posted(editId: editA))
        if order == .afterBind {
            document.noteEditReachedTerminalState(editId: editA, verdict: verdict)
        }
        wait(for: [done], timeout: 5)

        let error = try XCTUnwrap(result, line: line) as NSError?
        if writes {
            XCTAssertNil(error, "\(verdict) \(order)", line: line)
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "edited\n", line: line)
        } else {
            XCTAssertEqual(error?.domain, "com.openadviser.mdpreview.document", line: line)
            XCTAssertEqual(error?.code, 3, "\(verdict) \(order)", line: line)
            XCTAssertNotNil(error?.localizedRecoverySuggestion, line: line)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), line: line)
            XCTAssertTrue(document.isDocumentEdited, "stays dirty", line: line)
        }
    }

    func testAutosaveBypassesSettleEntirely() throws {
        let settler = SettlingControllerStub()
        let document = try makeDocument(text: "autosave\n", settler: settler)
        let url = temporarySaveURL("autosave.md")
        try createParentDirectory(for: url)

        let saved = expectation(description: "autosave completes without settling")
        document.save(to: url, ofType: "net.daringfireball.markdown",
                      for: .autosaveElsewhereOperation) { error in
            XCTAssertNil(error)
            saved.fulfill()
        }
        wait(for: [saved], timeout: 5)
        XCTAssertEqual(settler.settleCalls, 0)  // the carve-out: no settle round-trip
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }
}
