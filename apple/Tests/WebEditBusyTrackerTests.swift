//
//  WebEditBusyTrackerTests.swift
//  mdpreview — Tests
//
//  Locks the P0.7 ⌘Z-routing busy state (pure, event-driven).
//  The document undo manager must be withheld while a mutable web block edit is
//  open OR a commit's apply cycle is in flight; the edges below are the ONLY
//  clear paths (there is no documentApplySettled bridge message). The controller
//  contributes the Timer that emits `.timeout` and the render-generation serial
//  (the rendered-handshake clear is keyed to the tracked edit's
//  reconverge push by generation — an unrelated render must never clear); every
//  transition is here.
//

import XCTest

final class WebEditBusyTrackerTests: XCTestCase {

    private let editA = "edit-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let editB = "edit-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

    private func tracker(after events: [WebEditBusyTracker.Event]) -> WebEditBusyTracker {
        var t = WebEditBusyTracker()
        for event in events { t.apply(event) }
        return t
    }

    // MARK: Baseline

    func testInitiallyIdle() {
        XCTAssertFalse(WebEditBusyTracker().isBusy)
    }

    func testEditBlockStartedSetsBusy() {
        XCTAssertTrue(tracker(after: [.editBlockStarted]).isBusy)
    }

    // MARK: Cancel clears (a cancel triggers NO render)

    func testCancelClearsAnOpenEdit() {
        XCTAssertFalse(tracker(after: [.editBlockStarted, .editBlockCancelled]).isBusy)
    }

    func testCancelDoesNotClearAPendingCommitFromAnEarlierEdit() {
        // Edit A committed (receipt pending its apply render); a NEW edit B opens
        // and cancels — A's cycle is still in flight, so ⌘Z stays gated.
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .editBlockStarted,
            .editBlockCancelled,
        ])
        XCTAssertTrue(t.isBusy)
        XCTAssertEqual(t.pendingCommitEditId, editA)
    }

    // MARK: The rendered handshake is generation-KEYED,
    // never "any render"

    func testUnrelatedRenderDoesNotClearWhileAnEditIsOpen() {
        // setAppearance / export restore / external push complete while the mutable
        // textarea is still open: busy must survive, whatever the generation.
        let t = tracker(after: [.editBlockStarted, .renderHandshake(generation: 1)])
        XCTAssertTrue(t.isBusy)
        XCTAssertTrue(t.editOpen)
    }

    func testUnrelatedRenderDoesNotClearWhilePendingWithNoKeyedPush() {
        // The previously violated case: a receipt is pending but the reconverge
        // push has NOT been reported yet — an unrelated render's handshake (export
        // restore, appearance-driven, external push landing first) must not
        // re-enable document undo mid-cycle. Old behavior cleared here.
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .renderHandshake(generation: 1),
        ])
        XCTAssertTrue(t.isBusy)
        XCTAssertEqual(t.pendingCommitEditId, editA)
    }

    func testUnrelatedRenderIssuedBeforeThePushDoesNotClear() {
        // The push is keyed at generation 3; handshakes for pushes issued EARLIER
        // (generations 1–2) complete first (FIFO) and must not clear.
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 3),
            .renderHandshake(generation: 2),
        ])
        XCTAssertTrue(t.isBusy)
        XCTAssertEqual(t.pendingCommitEditId, editA)
    }

    func testKeyedRenderClears() {
        // The reconverge push's own handshake (generation == expected) completes
        // the tracked cycle.
        var t = tracker(after: [
            .editBlockStarted,
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 3),
        ])
        XCTAssertTrue(t.isBusy)
        XCTAssertEqual(t.pendingCommitEditId, editA)
        XCTAssertFalse(t.editOpen)
        t.apply(.renderHandshake(generation: 3))
        XCTAssertFalse(t.isBusy)
        XCTAssertNil(t.expectedRenderGeneration)
    }

    func testLaterGenerationAlsoClears() {
        // generation > expected: by FIFO a LATER push completing proves the
        // reconverge render already landed (its handshake was lost/miscounted).
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 3),
            .renderHandshake(generation: 4),
        ])
        XCTAssertFalse(t.isBusy)
    }

    func testOutOfOrderGenerationsClearOnlyAtTheExpectedSerial() {
        // Two unrelated pushes precede the reconverge push: their handshakes
        // (1, 2) keep busy; only the keyed serial (3) clears.
        var t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 3),
        ])
        t.apply(.renderHandshake(generation: 1))
        XCTAssertTrue(t.isBusy)
        t.apply(.renderHandshake(generation: 2))
        XCTAssertTrue(t.isBusy)
        t.apply(.renderHandshake(generation: 3))
        XCTAssertFalse(t.isBusy)
    }

    func testRenderWithANewEditOpenKeepsThePendingCommit() {
        // A's KEYED apply render lands while B is already open: neither B's open
        // state nor A's pending id may clear (conservative — the timer is the
        // eventual bound).
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 1),
            .editBlockStarted,
            .renderHandshake(generation: 1),
        ])
        XCTAssertTrue(t.isBusy)
        XCTAssertEqual(t.pendingCommitEditId, editA)
        XCTAssertTrue(t.editOpen)
    }

    func testReconvergePushWithNothingPendingIsANoOp() {
        // A push reported with no tracked commit must not arm a future spurious
        // clear (the generation belongs to no cycle).
        let t = tracker(after: [.reconvergePushIssued(generation: 5)])
        XCTAssertFalse(t.isBusy)
        XCTAssertNil(t.expectedRenderGeneration)
    }

    func testApplyReceiptDropsAStaleGenerationFromTheEarlierCycle() {
        // A new receipt re-keys the busy window; the PREVIOUS cycle's generation
        // must not let the next unrelated handshake clear the new cycle.
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 1),
            .renderHandshake(generation: 1),   // A's cycle completes
            .applyReceipt(editId: editB),      // new cycle, push not yet issued
            .renderHandshake(generation: 2),   // unrelated render
        ])
        XCTAssertTrue(t.isBusy)
        XCTAssertEqual(t.pendingCommitEditId, editB)
    }

    // MARK: settleEdits resolution edges (non-posting / in-flight)

    func testNonPostingSettleOutcomesClear() {
        for outcome: SettleEditsOutcome in [.idle, .cancelled, .unavailable] {
            let t = tracker(after: [.editBlockStarted, .settleResolved(outcome)])
            XCTAssertFalse(t.isBusy, "\(outcome) must clear busy (no render will come)")
        }
    }

    func testPostedSettleKeepsBusyKeyedToTheEditId() {
        let t = tracker(after: [.editBlockStarted, .settleResolved(.posted(editId: editB))])
        XCTAssertTrue(t.isBusy)
        XCTAssertFalse(t.editOpen)  // the commit closed the mutable edit
        XCTAssertEqual(t.pendingCommitEditId, editB)
    }

    func testPendingSettleKeepsBusyKeyedToTheInFlightEditId() {
        // Settle called while a commit was ALREADY in flight (committing:
        // the receipt — and its keyed push — are still to come).
        let t = tracker(after: [.settleResolved(.pending(editId: editA, phase: .committing))])
        XCTAssertTrue(t.isBusy)
        XCTAssertEqual(t.pendingCommitEditId, editA)
        XCTAssertNil(t.expectedRenderGeneration)
    }

    func testNewPendingEditCannotBeClearedByPreviousRender() {
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 2),
            .settleResolved(.pending(editId: editB, phase: .applying)),
            .renderHandshake(generation: 2),
        ])
        XCTAssertEqual(t.pendingCommitEditId, editB)
        XCTAssertNil(t.expectedRenderGeneration)
    }

    func testPendingApplyingSettlePreservesTheAlreadyKeyedPush() {
        // pending(.applying): didApplyEdit already ran and keyed the reconverge
        // push BEFORE the settle resolved — the settle must not drop that key, or
        // the push's own handshake could never clear.
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 2),
            .settleResolved(.pending(editId: editA, phase: .applying)),
            .renderHandshake(generation: 2),
        ])
        XCTAssertFalse(t.isBusy)
    }

    func testApplyReceiptAfterPostedSettleRekeysThenKeyedRenderClears() {
        // posted(A) → editApplied(A) receipt → keyed push → apply render: the full
        // happy chain.
        var t = tracker(after: [
            .editBlockStarted,
            .settleResolved(.posted(editId: editA)),
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 1),
        ])
        XCTAssertTrue(t.isBusy)
        t.apply(.renderHandshake(generation: 1))
        XCTAssertFalse(t.isBusy)
    }

    // MARK: Failure + timer escape hatches

    func testStageFailureClears() {
        XCTAssertFalse(tracker(after: [
            .editBlockStarted, .applyReceipt(editId: editA), .stageFailed,
        ]).isBusy)
    }

    func testTimeoutClearsEverything() {
        // The clearing render never came (dead bridge): the bounded timer must free
        // ⌘Z even with an edit "open" AND a keyed commit pending.
        let t = tracker(after: [
            .applyReceipt(editId: editA),
            .reconvergePushIssued(generation: 1),
            .editBlockStarted,
            .timeout,
        ])
        XCTAssertFalse(t.isBusy)
        XCTAssertNil(t.pendingCommitEditId)
        XCTAssertNil(t.expectedRenderGeneration)
    }
}
