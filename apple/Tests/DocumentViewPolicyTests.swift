//
//  DocumentViewPolicyTests.swift
//  mdpreview — Tests
//
//  Locks the document window's pure decision logic: the ViewState → content-host
//  routing map (the native editor appears ONLY in editing+source) and the Swift-side
//  block-edit gate (revision is the authoritative staleness key; bounds are checked
//  BEFORE any mutation). The AppKit view swapping itself is manual-QA territory.
//

import XCTest

final class DocumentViewPolicyTests: XCTestCase {

    // MARK: Surface routing map (all four combinations are legal)

    func testReadingRenderedRoutesToWebView() {
        XCTAssertEqual(
            DocumentViewPolicy.contentHost(for: ViewState(interaction: .reading, surface: .rendered)),
            .webView)
    }

    func testReadingSourceRoutesToWebView() {
        // Read-only sourceHtml pane — a DISTINCT surface from the editor.
        XCTAssertEqual(
            DocumentViewPolicy.contentHost(for: ViewState(interaction: .reading, surface: .source)),
            .webView)
    }

    func testEditingRenderedRoutesToWebView() {
        // Live-preview block editing (M2a) rides the webview; never a web textarea
        // for whole-doc editing.
        XCTAssertEqual(
            DocumentViewPolicy.contentHost(for: ViewState(interaction: .editing, surface: .rendered)),
            .webView)
    }

    func testEditingSourceRoutesToNativeEditor() {
        XCTAssertEqual(
            DocumentViewPolicy.contentHost(for: ViewState(interaction: .editing, surface: .source)),
            .sourceEditor)
    }

    // MARK: Settle-before-detach (P0.3)

    func testLeavingAnyWebHostWhileBusyNeedsSettle() {
        // All three web-hosted combinations: detaching the webview with an open/
        // in-flight edit must settle-and-wait first.
        for view in [
            ViewState(interaction: .editing, surface: .rendered),
            ViewState(interaction: .reading, surface: .rendered),
            ViewState(interaction: .reading, surface: .source),
        ] {
            XCTAssertTrue(
                DocumentViewPolicy.needsSettleBeforeDetach(view: view, webEditBusy: true),
                "leaving \(view) while busy must settle")
        }
    }

    func testLeavingRenderedEditorSettlesEvenAfterBusyTrackerTimeout() {
        XCTAssertTrue(DocumentViewPolicy.needsSettleBeforeDetach(
            view: ViewState(interaction: .editing, surface: .rendered), webEditBusy: false))
    }

    func testLeavingIdleReadingViewDetachesImmediately() {
        XCTAssertFalse(DocumentViewPolicy.needsSettleBeforeDetach(
            view: ViewState(interaction: .reading, surface: .rendered), webEditBusy: false))
    }

    func testLeavingTheNativeEditorNeverSettles() {
        // editing+source hosts the NSTextView — there is no webview to detach, so
        // even a busy tracker (pending commit from an earlier surface) never blocks.
        XCTAssertTrue(
            DocumentViewPolicy.contentHost(
                for: ViewState(interaction: .editing, surface: .source)) == .sourceEditor)
        XCTAssertFalse(DocumentViewPolicy.needsSettleBeforeDetach(
            view: ViewState(interaction: .editing, surface: .source), webEditBusy: true))
    }

    // MARK: Settled-detach outcome handling (P0.8 caller contract)

    private let detachEditId = "edit-cccccccccccccccccccccccccccccccc"

    func testNonPostingSettleOutcomesInstallImmediately() {
        // idle/cancelled/unavailable: nothing in flight (or bundle drift) — the
        // ring is never consulted (a lookup here would be a defect: no editId).
        for outcome: SettleEditsOutcome in [.idle, .cancelled, .unavailable] {
            let decision = DocumentViewPolicy.settledDetachDecision(for: outcome) { _ in
                XCTFail("no editId to look up for \(outcome)")
                return false
            }
            XCTAssertEqual(decision, .installNow, "\(outcome) must install immediately")
        }
    }

    func testPostedAndBothPendingPhasesAwaitTheVerdict() {
        // These are NOT terminal — installing the editor here
        // detached the webview mid-commit and could drop the user's edit.
        for outcome: SettleEditsOutcome in [
            .posted(editId: detachEditId),
            .pending(editId: detachEditId, phase: .committing),
            .pending(editId: detachEditId, phase: .applying),
        ] {
            var consulted: String?
            let decision = DocumentViewPolicy.settledDetachDecision(for: outcome) { editId in
                consulted = editId
                return false
            }
            XCTAssertEqual(decision, .awaitEdit(editId: detachEditId), "\(outcome) must wait")
            XCTAssertEqual(consulted, detachEditId, "ring must be consulted first")
        }
    }

    func testAlreadyTerminalEditInstallsInsteadOfWaiting() {
        // The verdict RACED AHEAD of the settle resolution (the recent-terminal ring):
        // parking on it would only ever hit the bounded timeout.
        for outcome: SettleEditsOutcome in [
            .posted(editId: detachEditId),
            .pending(editId: detachEditId, phase: .committing),
            .pending(editId: detachEditId, phase: .applying),
        ] {
            let decision = DocumentViewPolicy.settledDetachDecision(for: outcome) { editId in
                editId == detachEditId
            }
            XCTAssertEqual(decision, .installNow, "\(outcome) with a terminal verdict installs")
        }
    }

    // MARK: Block-edit validation

    func testMatchingRevisionAndInBoundsRangeApplies() {
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 4, currentRevision: 4, startLine: 0, endLine: 3, lineCount: 10),
            .apply)
    }

    func testStaleRevisionIsRejectedBeforeRangeChecks() {
        // Even a wildly invalid range reports STALE first: the revision gate runs
        // before anything else (the edit was made against a different document).
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 3, currentRevision: 4, startLine: -5, endLine: 99, lineCount: 10),
            .staleRevision)
    }

    func testInsertionAtEOFIsInBounds() {
        // start == end == lineCount is a pure EOF insertion (locked semantics).
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 1, currentRevision: 1, startLine: 10, endLine: 10, lineCount: 10),
            .apply)
    }

    func testEmptyDocumentAcceptsOnlyZeroZero() {
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 1, currentRevision: 1, startLine: 0, endLine: 0, lineCount: 0),
            .apply)
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 1, currentRevision: 1, startLine: 0, endLine: 1, lineCount: 0),
            .invalidRange)
    }

    func testNegativeStartIsInvalid() {
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 1, currentRevision: 1, startLine: -1, endLine: 0, lineCount: 5),
            .invalidRange)
    }

    func testInvertedRangeIsInvalid() {
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 1, currentRevision: 1, startLine: 3, endLine: 2, lineCount: 5),
            .invalidRange)
    }

    func testEndPastLineCountIsInvalid() {
        XCTAssertEqual(
            BlockEditValidator.validate(
                editRevision: 1, currentRevision: 1, startLine: 0, endLine: 6, lineCount: 5),
            .invalidRange)
    }

    // MARK: Full editApplied gate — correlation + idempotency

    private let sessionToken = "doc-session-token-0001"
    private let validEditId = "edit-0123456789abcdef0123456789abcdef"

    private func fullValidate(
        editId: String? = nil,
        renderToken: String? = nil,
        applied: AppliedEditIDRing = AppliedEditIDRing(),
        editRevision: Int = 1,
        currentRevision: Int = 1,
        startLine: Int = 0,
        endLine: Int = 1,
        lineCount: Int = 5
    ) -> BlockEditValidator.Verdict {
        BlockEditValidator.validate(
            editId: editId ?? validEditId,
            renderToken: renderToken ?? sessionToken,
            sessionRenderToken: sessionToken,
            appliedEditIds: applied,
            editRevision: editRevision,
            currentRevision: currentRevision,
            startLine: startLine,
            endLine: endLine,
            lineCount: lineCount)
    }

    func testFullyValidEditApplies() {
        XCTAssertEqual(fullValidate(), .apply)
    }

    func testForeignRenderTokenIsRejected() {
        // A well-formed token that is NOT this window's session token: the message
        // was not produced by this render session.
        XCTAssertEqual(
            fullValidate(renderToken: "some-other-token-0002"), .tokenMismatch)
    }

    func testTokenMismatchWinsOverEveryOtherDefect() {
        // Correlation is the FIRST gate: even a malformed id + stale revision +
        // absurd range reports the mismatch.
        XCTAssertEqual(
            fullValidate(
                editId: "BAD", renderToken: "some-other-token-0002",
                editRevision: 0, currentRevision: 9, startLine: -4, endLine: 99),
            .tokenMismatch)
    }

    func testMalformedEditIdIsRejected() {
        XCTAssertEqual(fullValidate(editId: "short"), .malformedEditId)         // < 16 chars
        XCTAssertEqual(fullValidate(editId: ""), .malformedEditId)
        XCTAssertEqual(
            fullValidate(editId: "EDIT-0123456789ABCDEF0123456789ABCDEF"),      // uppercase
            .malformedEditId)
        XCTAssertEqual(
            fullValidate(editId: "edit_0123456789abcdef0123456789abcd"),        // underscore
            .malformedEditId)
        XCTAssertEqual(
            fullValidate(editId: String(repeating: "a", count: 129)),           // too long
            .malformedEditId)
        XCTAssertEqual(
            fullValidate(editId: validEditId + "\n"),                           // sneaky newline
            .malformedEditId)
    }

    func testMalformedEditIdWinsOverStalenessAndBounds() {
        XCTAssertEqual(
            fullValidate(editId: "short", editRevision: 0, currentRevision: 9,
                         startLine: -1, endLine: 99),
            .malformedEditId)
    }

    func testDuplicateEditIdIsRejectedBeforeRevisionAndBounds() {
        var applied = AppliedEditIDRing()
        applied.record(validEditId)
        // The classic replay: the SAME message re-delivered — same id, and by now a
        // stale revision. It must report duplicate (idempotency), never re-splice.
        XCTAssertEqual(
            fullValidate(applied: applied, editRevision: 0, currentRevision: 9,
                         startLine: -1, endLine: 99),
            .duplicateEditId)
        // And an exact immediate replay (still-valid revision) is equally rejected.
        XCTAssertEqual(fullValidate(applied: applied), .duplicateEditId)
    }

    func testStaleRevisionAndBoundsStillGateAfterTheNewChecks() {
        XCTAssertEqual(fullValidate(editRevision: 3, currentRevision: 4), .staleRevision)
        XCTAssertEqual(fullValidate(startLine: 3, endLine: 2), .invalidRange)
    }

    // MARK: AppliedEditIDRing (bounded idempotency window)

    func testRingRecordsAndAnswersMembership() {
        var ring = AppliedEditIDRing()
        XCTAssertFalse(ring.contains("edit-aaaaaaaaaaaaaaaa"))
        ring.record("edit-aaaaaaaaaaaaaaaa")
        XCTAssertTrue(ring.contains("edit-aaaaaaaaaaaaaaaa"))
        // Re-recording the same id is a no-op (no double entry to evict later).
        ring.record("edit-aaaaaaaaaaaaaaaa")
        XCTAssertTrue(ring.contains("edit-aaaaaaaaaaaaaaaa"))
    }

    func testRingEvictsOldestPastCapacity() {
        var ring = AppliedEditIDRing(capacity: 3)
        ring.record("edit-aaaaaaaaaaaaaaa1")
        ring.record("edit-aaaaaaaaaaaaaaa2")
        ring.record("edit-aaaaaaaaaaaaaaa3")
        XCTAssertTrue(ring.contains("edit-aaaaaaaaaaaaaaa1"))
        ring.record("edit-aaaaaaaaaaaaaaa4")  // evicts the oldest (…1)
        XCTAssertFalse(ring.contains("edit-aaaaaaaaaaaaaaa1"))
        XCTAssertTrue(ring.contains("edit-aaaaaaaaaaaaaaa2"))
        XCTAssertTrue(ring.contains("edit-aaaaaaaaaaaaaaa3"))
        XCTAssertTrue(ring.contains("edit-aaaaaaaaaaaaaaa4"))
    }

    func testRingDefaultCapacityIs64() {
        var ring = AppliedEditIDRing()
        XCTAssertEqual(ring.capacity, 64)
        for i in 0..<65 {
            ring.record("edit-id-number-\(String(format: "%04d", i))")
        }
        XCTAssertFalse(ring.contains("edit-id-number-0000"))  // evicted
        XCTAssertTrue(ring.contains("edit-id-number-0001"))
        XCTAssertTrue(ring.contains("edit-id-number-0064"))
    }

    // MARK: Typing-undo-group flag heal

    func testStaleOpenFlagAtLevelZeroHeals() {
        // `undo()` at level 1 closed the group itself: flag true + level 0 = stale.
        XCTAssertFalse(TypingUndoCoalescing.healedOpenFlag(flagOpen: true, groupingLevel: 0))
    }

    func testGenuinelyOpenFlagSurvivesHeal() {
        XCTAssertTrue(TypingUndoCoalescing.healedOpenFlag(flagOpen: true, groupingLevel: 1))
    }

    func testClosedFlagIsUntouchedAtAnyLevel() {
        XCTAssertFalse(TypingUndoCoalescing.healedOpenFlag(flagOpen: false, groupingLevel: 0))
        // Level > 0 with our flag closed = someone ELSE's group; never claim it.
        XCTAssertFalse(TypingUndoCoalescing.healedOpenFlag(flagOpen: false, groupingLevel: 2))
    }

    func testShouldEndGroupOnlyOutsideUndoRedoAtPositiveLevel() {
        XCTAssertTrue(TypingUndoCoalescing.shouldEndGroup(
            groupingLevel: 1, isUndoing: false, isRedoing: false))
        // Level 0: undo() already closed it — ending again would crash (unbalance).
        XCTAssertFalse(TypingUndoCoalescing.shouldEndGroup(
            groupingLevel: 0, isUndoing: false, isRedoing: false))
        // During undo/redo a positive level is the manager's own internal group.
        XCTAssertFalse(TypingUndoCoalescing.shouldEndGroup(
            groupingLevel: 1, isUndoing: true, isRedoing: false))
        XCTAssertFalse(TypingUndoCoalescing.shouldEndGroup(
            groupingLevel: 1, isUndoing: false, isRedoing: true))
    }

    // MARK: Raw-editor scale guard

    func testRawEditorEditableUpToTheCap() {
        XCTAssertTrue(DocumentViewPolicy.rawEditorIsEditable(byteCount: 0))
        XCTAssertTrue(DocumentViewPolicy.rawEditorIsEditable(
            byteCount: DocumentViewPolicy.rawEditorEditableByteCap))
    }

    func testRawEditorReadOnlyAboveTheCap() {
        XCTAssertFalse(DocumentViewPolicy.rawEditorIsEditable(
            byteCount: DocumentViewPolicy.rawEditorEditableByteCap + 1))
    }

    func testRawEditorCapIsFourMegabytes() {
        // Locked to the appex render hard scale (JSCPreRenderer.maxMarkdownBytes).
        XCTAssertEqual(DocumentViewPolicy.rawEditorEditableByteCap, 4 * 1024 * 1024)
    }

    // MARK: Save-refused write gate

    private let refusal = "This document can't be saved in its current encoding."

    func testSaveRefusedForcesEditingOff() {
        XCTAssertTrue(DocumentViewPolicy.editingAllowed(saveRefused: false))
        XCTAssertFalse(DocumentViewPolicy.editingAllowed(saveRefused: true))
    }

    func testSaveRefusedMakesTheRawEditorReadOnlyAtAnySize() {
        XCTAssertFalse(DocumentViewPolicy.rawEditorIsEditable(byteCount: 0, saveRefused: true))
        XCTAssertFalse(DocumentViewPolicy.rawEditorIsEditable(byteCount: 4, saveRefused: true))
        XCTAssertTrue(DocumentViewPolicy.rawEditorIsEditable(byteCount: 4, saveRefused: false))
        // The byte cap still applies on its own.
        XCTAssertFalse(DocumentViewPolicy.rawEditorIsEditable(
            byteCount: DocumentViewPolicy.rawEditorEditableByteCap + 1, saveRefused: false))
    }

    func testSaveRefusedAdmitsOnlyReadingAndKeepsTheSurface() {
        for surface in [Surface.rendered, .source] {
            XCTAssertEqual(
                DocumentViewPolicy.admittedView(
                    ViewState(interaction: .editing, surface: surface), saveRefused: true),
                ViewState(interaction: .reading, surface: surface))
            let reading = ViewState(interaction: .reading, surface: surface)
            XCTAssertEqual(DocumentViewPolicy.admittedView(reading, saveRefused: true), reading)
        }
        // A save-refused document can therefore never reach the native editor.
        XCTAssertEqual(
            DocumentViewPolicy.contentHost(for: DocumentViewPolicy.admittedView(
                ViewState(interaction: .editing, surface: .source), saveRefused: true)),
            .webView)
    }

    func testWritableDocumentAdmitsEditing() {
        for surface in [Surface.rendered, .source] {
            let editing = ViewState(interaction: .editing, surface: surface)
            XCTAssertEqual(DocumentViewPolicy.admittedView(editing, saveRefused: false), editing)
        }
    }

    func testSaveRefusedNoticeShowsTheExplanationOnceEditIsAttempted() {
        XCTAssertNil(DocumentViewPolicy.readOnlyNotice(
            contentHost: .webView, byteCount: 4, saveRefused: true,
            saveRefusalExplanation: refusal, editAttempted: false))
        XCTAssertEqual(DocumentViewPolicy.readOnlyNotice(
            contentHost: .webView, byteCount: 4, saveRefused: true,
            saveRefusalExplanation: refusal, editAttempted: true), refusal)
        // The raw editor always explains, and the refusal outranks the size notice.
        XCTAssertEqual(DocumentViewPolicy.readOnlyNotice(
            contentHost: .sourceEditor,
            byteCount: DocumentViewPolicy.rawEditorEditableByteCap + 1,
            saveRefused: true, saveRefusalExplanation: refusal, editAttempted: false), refusal)
    }

    func testOversizeNoticeShowsOnlyInTheRawEditor() {
        let over = DocumentViewPolicy.rawEditorEditableByteCap + 1
        XCTAssertEqual(DocumentViewPolicy.readOnlyNotice(
            contentHost: .sourceEditor, byteCount: over, saveRefused: false,
            saveRefusalExplanation: "", editAttempted: false),
            "This document is larger than 4 MB, so the source editor is read-only.")
        XCTAssertNil(DocumentViewPolicy.readOnlyNotice(
            contentHost: .webView, byteCount: over, saveRefused: false,
            saveRefusalExplanation: "", editAttempted: true))
        XCTAssertNil(DocumentViewPolicy.readOnlyNotice(
            contentHost: .sourceEditor, byteCount: 4, saveRefused: false,
            saveRefusalExplanation: "", editAttempted: true))
    }

    // MARK: Export web-capture plan

    private func plan(
        interaction: Interaction = .reading,
        surface: Surface = .rendered,
        appearance: Appearance = .light,
        mermaidTheme: String = "default",
        dirty: Bool = false
    ) -> DocumentViewPolicy.ExportCapturePlan {
        DocumentViewPolicy.exportCapturePlan(
            userView: ViewState(interaction: interaction, surface: surface),
            appearance: appearance,
            mermaidTheme: mermaidTheme,
            webDocumentDirty: dirty)
    }

    func testRenderedCleanLightNeedsNothing() {
        // The fast path: the live webview already shows exactly what the export
        // must capture — no temporary render, nothing to restore.
        let p = plan()
        XCTAssertFalse(p.needsExportRender)
        XCTAssertFalse(p.needsRestoreRender)
        XCTAssertFalse(p.needsEditorReattach)
        XCTAssertEqual(p.exportView, ViewState(interaction: .reading, surface: .rendered))
    }

    func testStaleBufferForcesExportRenderButNoRestore() {
        // Confirmed defect: exporting with a dirty buffer captured
        // the PREVIOUS document. The export render brings the web view current —
        // which is ALSO the correct post-export state, so no restore render.
        let p = plan(dirty: true)
        XCTAssertTrue(p.needsExportRender)
        XCTAssertFalse(p.needsRestoreRender)
        XCTAssertFalse(p.needsEditorReattach)
    }

    func testReadingSourceSurfaceFlipsAndRestores() {
        let p = plan(surface: .source)
        XCTAssertTrue(p.needsExportRender)
        XCTAssertTrue(p.needsRestoreRender)
        XCTAssertFalse(p.needsEditorReattach)   // reading+source is still the webview
        XCTAssertEqual(p.exportView, ViewState(interaction: .reading, surface: .rendered))
    }

    func testEditingSourceReattachesTheWebViewAndRestoresTheEditor() {
        // Confirmed defect: in editing+source the webview is DETACHED — PDF printed
        // blank. The plan attaches it, flips to rendered, then restores the editor.
        let p = plan(interaction: .editing, surface: .source)
        XCTAssertTrue(p.needsExportRender)
        XCTAssertTrue(p.needsRestoreRender)
        XCTAssertTrue(p.needsEditorReattach)
        XCTAssertEqual(p.exportView, ViewState(interaction: .editing, surface: .rendered))
    }

    func testDarkAppearanceForcesLightExportRenderAndRestore() {
        // Confirmed defect: dark Mermaid SVGs were captured into forced-
        // light exports. Dark appearance ⇒ temporary light render + restore.
        let p = plan(appearance: .dark, mermaidTheme: "dark")
        XCTAssertTrue(p.needsExportRender)
        XCTAssertTrue(p.needsRestoreRender)
        XCTAssertFalse(p.needsEditorReattach)
    }

    func testNonDefaultMermaidThemeAloneForcesExportRenderAndRestore() {
        let p = plan(mermaidTheme: "forest")
        XCTAssertTrue(p.needsExportRender)
        XCTAssertTrue(p.needsRestoreRender)
    }

    func testDirtyPlusSurfaceFlipStillRestores() {
        let p = plan(surface: .source, dirty: true)
        XCTAssertTrue(p.needsExportRender)
        XCTAssertTrue(p.needsRestoreRender)
    }

    func testEditingRenderedCleanLightNeedsNothing() {
        let p = plan(interaction: .editing)
        XCTAssertFalse(p.needsExportRender)
        XCTAssertFalse(p.needsRestoreRender)
        XCTAssertFalse(p.needsEditorReattach)
        XCTAssertEqual(p.exportView, ViewState(interaction: .editing, surface: .rendered))
    }
}
