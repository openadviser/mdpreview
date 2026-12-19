//
//  DocumentViewPolicy.swift
//  mdpreview — App/Document
//
//  Pure decision logic for the document window (headless-tested; no AppKit views).
//   - `contentHost(for:)` is the locked ViewState → surface routing map (v1.1 plan,
//     "Editing architecture"): the native NSTextView editor appears ONLY in
//     editing+source; every other combination renders in the hardened webview
//     (editing+rendered shows the rendered doc — block-edit wiring itself is M2a).
//   - `BlockEditValidator` is the Swift-side gate for web-originated `editApplied`
//     messages: correlation (renderToken), idempotency (editId shape + replay), then
//     revision + bounds — ALL validated BEFORE any buffer mutation
//     (documentRevision is the authoritative staleness key; contract v2).
//   - `TypingUndoCoalescing` is the pure core of the controller's typing-undo-group
//     bookkeeping (flag heal + close guard).
//   - `rawEditorEditableByteCap` is the raw-editor scale guard; `editingAllowed` /
//     `admittedView` / `readOnlyNotice` gate a save-refused document to read-only.
//

import Foundation

/// Which native view hosts the document content for a given `ViewState`.
enum DocumentContentHost: Equatable {
    /// The shared hardened `WebPreviewHost` webview (rendered OR read-only source pane).
    case webView
    /// The native raw-source `NSTextView` editor (never a web textarea for whole-doc
    /// editing — plan invariant).
    case sourceEditor
}

enum DocumentViewPolicy {

    /// The locked surface-routing map. All four ViewState combinations are legal:
    ///   reading+rendered  → webview
    ///   reading+source    → webview (read-only `sourceHtml` pane — a DISTINCT surface
    ///                       from the editor)
    ///   editing+rendered  → webview (live-preview block editing lands in M2a)
    ///   editing+source    → native NSTextView editor
    static func contentHost(for view: ViewState) -> DocumentContentHost {
        if view.interaction == .editing && view.surface == .source {
            return .sourceEditor
        }
        return .webView
    }

    // MARK: Settle-before-detach (P0.3)

    /// Always settle when leaving rendered editing. Individual keystrokes stay
    /// in WebKit, so the undo busy timer can expire with a live textarea.
    /// A reading view can also have a commit left over from a previous mode.
    static func needsSettleBeforeDetach(view: ViewState, webEditBusy: Bool) -> Bool {
        contentHost(for: view) == .webView && (view.interaction == .editing || webEditBusy)
    }

    /// What the settled detach does with a resolved settle outcome (P0.8 caller
    /// contract: `.posted`/`.pending` are NOT terminal; installing
    /// the editor for every outcome detached the webview mid-commit).
    enum SettledDetachDecision: Equatable {
        /// Nothing left in flight — install the source editor now.
        case installNow
        /// A commit for `editId` has NOT reached its terminal verdict: keep the
        /// webview attached and wait (bounded) for `didApplyEdit`'s verdict.
        case awaitEdit(editId: String)
    }

    /// An unrelated document push can put the viewer in the applying phase.
    /// Only a verdict for this edit proves that the native buffer is ready.
    static func settledDetachDecision(
        for outcome: SettleEditsOutcome,
        editAlreadyTerminal: (String) -> Bool
    ) -> SettledDetachDecision {
        switch outcome {
        case .idle, .cancelled, .unavailable:
            return .installNow
        case .posted(let editId), .pending(let editId, _):
            return editAlreadyTerminal(editId) ? .installNow : .awaitEdit(editId: editId)
        }
    }

    // MARK: Raw-editor scale guard

    /// Byte cap above which the raw source editor opens READ-ONLY (with a notice).
    ///
    /// CONSTRAINT: a whole-document `NSTextView` re-syncs the canonical
    /// `MarkdownTextBuffer` (full line-index rebuild) on every coalescing boundary,
    /// and undo snapshots hold whole-buffer copies — at multi-megabyte sizes that
    /// churn (plus per-keystroke layout) degrades far past the render path's own
    /// ceilings. 4 MB matches the appex render hard scale (JSCPreRenderer
    /// `maxMarkdownBytes = 4 MB`; the appex soft cap is 1 MB): documents the render
    /// pipeline refuses to process wholesale should not be silently editable either.
    /// Reading remains fully available; only WRITE affordances are withheld.
    static let rawEditorEditableByteCap = 4 * 1024 * 1024

    /// Whether the raw editor may be editable for a document of `byteCount` UTF-8
    /// bytes. Pure — the controller feeds it the buffer size at surface switch.
    static func rawEditorIsEditable(byteCount: Int) -> Bool {
        byteCount <= rawEditorEditableByteCap
    }

    /// The raw editor's editability from BOTH read-only causes: the byte cap above
    /// and a document whose every save is refused (`saveRefused`). Pure.
    static func rawEditorIsEditable(byteCount: Int, saveRefused: Bool) -> Bool {
        !saveRefused && rawEditorIsEditable(byteCount: byteCount)
    }

    /// Notice text for the byte-cap read-only editor.
    static var oversizeNotice: String {
        let megabytes = rawEditorEditableByteCap / (1024 * 1024)
        return "This document is larger than \(megabytes) MB, so the source editor is read-only."
    }

    // MARK: Save-refused write gate

    /// Whether the Edit interaction (raw editor AND rendered block editing) is
    /// available. A document whose every save is refused for its encoding
    /// (`MarkdownDocument.isSaveRefusedForEncoding`) is read-only on both editing
    /// surfaces, so edits never pile up that no Save or autosave can keep. The
    /// value is also the `capabilities.editing` grant on every document render
    /// request. Save's own refusal stays as a backstop.
    static func editingAllowed(saveRefused: Bool) -> Bool {
        !saveRefused
    }

    /// The view the window may actually apply for a requested one: a save-refused
    /// document never enters the editing interaction (the surface is kept). This
    /// coercion also keeps renders valid, because the viewer rejects an editing view
    /// without the editing capability. Pure.
    static func admittedView(_ requested: ViewState, saveRefused: Bool) -> ViewState {
        guard requested.interaction == .editing, !editingAllowed(saveRefused: saveRefused) else {
            return requested
        }
        return ViewState(interaction: .reading, surface: requested.surface)
    }

    /// Text for the window's non-modal read-only notice bar, or nil to hide it.
    ///  - A save-refused document shows `saveRefusalExplanation` once the user has
    ///    tried to enter Edit (`editAttempted`), or whenever the raw editor shows.
    ///  - Otherwise, the raw editor over the byte cap shows `oversizeNotice`.
    /// Pure.
    static func readOnlyNotice(
        contentHost: DocumentContentHost,
        byteCount: Int,
        saveRefused: Bool,
        saveRefusalExplanation: String,
        editAttempted: Bool
    ) -> String? {
        if saveRefused, editAttempted || contentHost == .sourceEditor {
            return saveRefusalExplanation
        }
        if contentHost == .sourceEditor, !rawEditorIsEditable(byteCount: byteCount) {
            return oversizeNotice
        }
        return nil
    }

    // MARK: Export web-capture orchestration

    /// Pure decision core of the web-capture export orchestration. A web-capture
    /// export (HTML/PDF) must photograph a LIVE, CURRENT, LIGHT rendered surface:
    ///  - stale buffer (fix 1): the webview last rendered an older document —
    ///    a capture would export text the user no longer sees;
    ///  - source surface (fix 1): the rendered surface is not showing (and in
    ///    editing+source the webview is DETACHED — PDF prints blank);
    ///  - dark appearance / non-default Mermaid theme (fix 2): print.css and the
    ///    HTML assembly force a light document, so dark-themed Mermaid SVGs (and a
    ///    dark live render) must be re-rendered light before capture.
    /// After the capture the user's EXACT prior state is restored.
    struct ExportCapturePlan: Equatable {
        /// The temporary view the export render carries: the user's interaction on
        /// the RENDERED surface (locked: {current interaction, surface: rendered}).
        let exportView: ViewState
        /// Push a full export render (rendered surface, light appearance, default
        /// Mermaid theme) and AWAIT the rendered handshake before capturing.
        let needsExportRender: Bool
        /// After the capture, re-render with the user's exact ViewState + the live
        /// appearance (undo the temporary export render).
        let needsRestoreRender: Bool
        /// The native source editor was showing: attach the webview for the capture
        /// and reinstall the editor (with focus) afterwards.
        let needsEditorReattach: Bool
    }

    /// Builds the capture plan from the CURRENT window state. Pure — the controller
    /// feeds it the user's ViewState, the live appearance, the mermaid theme the live
    /// render used, and whether the buffer changed since the last web push.
    static func exportCapturePlan(
        userView: ViewState,
        appearance: Appearance,
        mermaidTheme: String,
        webDocumentDirty: Bool
    ) -> ExportCapturePlan {
        let surfaceFlip = userView.surface != .rendered
        let appearanceOverride = appearance != .light || mermaidTheme != "default"
        return ExportCapturePlan(
            exportView: ViewState(interaction: userView.interaction, surface: .rendered),
            needsExportRender: webDocumentDirty || surfaceFlip || appearanceOverride,
            needsRestoreRender: surfaceFlip || appearanceOverride,
            needsEditorReattach: contentHost(for: userView) == .sourceEditor)
    }
}

// MARK: - Web-edit busy tracking (P0.7 ⌘Z routing; pure core)

/// Pure event-driven core of the controller's `webEditBusy` state: "may the DOCUMENT's
/// NSUndoManager serve ⌘Z right now?" — NO while a mutable web block edit is open OR a
/// commit/apply cycle is in flight (an undo replayed onto the buffer mid-cycle would
/// splice against text the web layer is about to replace). There is no
/// `documentApplySettled` bridge message, so the busy window is reconstructed
/// from Swift-visible edges:
///
///   SET   — `editBlockStarted`; `editApplied` receipt (keys `pendingCommitEditId`).
///   CLEAR — `editBlockCancelled` (a cancel triggers NO render — without this edge
///           ⌘Z stays dead until the timer); settleEdits non-posting results (same
///           reasoning — idle/cancelled/unavailable produce no render); the rendered
///           handshake KEYED to the tracked edit's reconverge push by RENDER
///           GENERATION (see `.renderHandshake(generation:)`);
///           `didFailStage`; a bounded controller timer (a failed render must never
///           leave ⌘Z dead).
///
/// Headless-testable like `TypingUndoCoalescing`: the controller owns only the Timer
/// and the render-generation serial (it stamps every native-issued render /
/// applyDocumentText push and every rendered handshake); every transition lives here.
struct WebEditBusyTracker: Equatable {

    enum Event: Equatable {
        /// `editBlockStarted` arrived — a mutable textarea is open in the web pane.
        case editBlockStarted
        /// `editBlockCancelled` arrived (Escape / clean blur).
        case editBlockCancelled
        /// `editApplied` RECEIPT (before validation — every verdict path re-renders,
        /// so the busy window keys to this edit's apply push either way).
        case applyReceipt(editId: String)
        /// The controller ISSUED the tracked edit's reconverge push (every
        /// `didApplyEdit` verdict path re-renders) — `generation` is the serial the
        /// controller stamped on that push. Arms the keyed clear below.
        case reconvergePushIssued(generation: Int)
        /// `rendered` handshake (`didRenderHeight`), stamped with the completion
        /// serial (handshakes consume native-issued pushes IN ORDER — FIFO bridge).
        case renderHandshake(generation: Int)
        /// A `settleEdits` call resolved with this outcome.
        case settleResolved(SettleEditsOutcome)
        /// `didFailStage` — the render that would have cleared us failed.
        case stageFailed
        /// The controller's bounded busy timer (~10 s) fired — dead-bridge escape hatch.
        case timeout
    }

    /// A mutable block edit is open (textarea live in the web pane).
    private(set) var editOpen = false
    /// The editId whose commit → apply-push → rendered cycle is in flight
    /// (`pendingWebCommitEditID` in the plan): set at `editApplied` receipt, cleared
    /// by a rendered handshake at/after the reconverge push's generation.
    private(set) var pendingCommitEditId: String?
    /// Render generation of the tracked edit's reconverge push (nil until the
    /// controller issues + reports it). WITHOUT this key, ANY rendered
    /// handshake with no open edit cleared `pendingCommitEditId` — an unrelated
    /// render (export restore, appearance-driven, external push) issued BEFORE the
    /// reconverge push re-enabled document undo mid-cycle (a P0.7 violation).
    private(set) var expectedRenderGeneration: Int?

    var isBusy: Bool { editOpen || pendingCommitEditId != nil }

    mutating func apply(_ event: Event) {
        switch event {
        case .editBlockStarted:
            editOpen = true
        case .editBlockCancelled:
            // Clear the OPEN edit only — a pending commit from an earlier edit
            // still gates ⌘Z until its apply render (or the timer) lands.
            editOpen = false
        case .applyReceipt(let editId):
            // The commit closed the mutable edit (web-side the textarea is now an
            // inert ghost); the busy window re-keys to THIS edit's apply push, which
            // the controller issues synchronously in the same didApplyEdit handler
            // and then reports via `.reconvergePushIssued`. Any generation from an
            // earlier cycle is stale for the new key — drop it.
            editOpen = false
            pendingCommitEditId = editId
            expectedRenderGeneration = nil
        case .reconvergePushIssued(let generation):
            // Only meaningful while a commit cycle is tracked; a push reported with
            // nothing pending must not arm a future spurious clear.
            guard pendingCommitEditId != nil else { return }
            expectedRenderGeneration = generation
        case .renderHandshake(let generation):
            // Keyed by generation, never "any render": clear only when the
            // handshake completes the tracked edit's reconverge push (generation >=
            // expected — `>` covers a later push that, by FIFO, proves the
            // reconverge render already landed) AND no mutable edit is open. An
            // unrelated render issued BEFORE the push carries a LOWER generation
            // and must not clear; with `expected` still nil the
            // push hasn't even been issued, so nothing may clear. A generation
            // miscount is conservative by construction: a lost handshake only
            // delays the clear (bounded by the escape timer), never advances it.
            if !editOpen, let expected = expectedRenderGeneration, generation >= expected {
                pendingCommitEditId = nil
                expectedRenderGeneration = nil
            }
        case .settleResolved(let outcome):
            switch outcome {
            case .idle, .cancelled, .unavailable:
                // Non-posting settles trigger no render; .unavailable is bundle
                // drift — an old bundle has no commit machinery to wait on.
                editOpen = false
                pendingCommitEditId = nil
                expectedRenderGeneration = nil
            case .posted(let editId), .pending(let editId, _):
                // A commit is (now) in flight: keep gating on ITS editId. The
                // `editApplied` receipt that follows re-keys to the same id.
                // Preserve a push already issued for this edit, but never let
                // an earlier edit's render handshake clear a newer commit.
                if pendingCommitEditId != editId { expectedRenderGeneration = nil }
                editOpen = false
                pendingCommitEditId = editId
            }
        case .stageFailed, .timeout:
            // The clearing render failed / never came — ⌘Z must not stay dead.
            editOpen = false
            pendingCommitEditId = nil
            expectedRenderGeneration = nil
        }
    }
}

// MARK: - Typing-undo-group coalescing (pure core)

/// Pure decision core of `DocumentWindowController`'s typing-undo-group bookkeeping.
/// The controller mirrors "did I open a group?" in a Bool that can DESYNC from the
/// manager: `NSUndoManager.undo()` at grouping level 1 closes the open group ITSELF,
/// leaving the flag `true` while the level is 0. If the stale flag then suppresses a
/// `beginUndoGrouping`, the NEXT close would call `endUndoGrouping` unbalanced —
/// an NSInternalInconsistencyException (crash).
enum TypingUndoCoalescing {

    /// Heals the controller's `typingUndoGroupOpen` flag BEFORE it decides whether
    /// to open a group: a flag claiming "open" at grouping level 0 is stale (the
    /// manager closed the group behind our back) and must reset to `false`.
    static func healedOpenFlag(flagOpen: Bool, groupingLevel: Int) -> Bool {
        (flagOpen && groupingLevel == 0) ? false : flagOpen
    }

    /// Whether `closeTypingUndoGroup` may call `endUndoGrouping`. Two never-unbalance
    /// guards: `undo()` at level 1 closes the open group itself (level is already 0),
    /// and DURING undo/redo any positive level belongs to the manager's own internal
    /// (redo-registration) group — not ours.
    static func shouldEndGroup(groupingLevel: Int, isUndoing: Bool, isRedoing: Bool) -> Bool {
        groupingLevel > 0 && !isUndoing && !isRedoing
    }
}

// MARK: - Applied-edit idempotency ring

/// Bounded ring of successfully applied `editId`s — the host-side idempotency set.
/// A replayed `editApplied` (webview re-delivery, duplicated bridge message) must be
/// rejected BEFORE revision/bounds checks so it can never double-splice. Bounded so
/// a hostile/looping web layer cannot grow host memory: oldest ids are evicted FIFO
/// once `capacity` is exceeded (a replay older than the window is still caught by
/// the revision gate, which has moved on).
struct AppliedEditIDRing {
    private var order: [String] = []
    private var members: Set<String> = []
    let capacity: Int

    init(capacity: Int = 64) {
        self.capacity = max(1, capacity)
    }

    func contains(_ id: String) -> Bool {
        members.contains(id)
    }

    /// Records a successfully applied id, evicting the oldest past capacity.
    mutating func record(_ id: String) {
        guard !members.contains(id) else { return }
        order.append(id)
        members.insert(id)
        if order.count > capacity {
            members.remove(order.removeFirst())
        }
    }
}

/// Validates a web-originated block edit against the canonical buffer BEFORE any
/// mutation. Pure — the window controller feeds it the document's current revision
/// and line count.
enum BlockEditValidator {

    enum Verdict: Equatable {
        /// All gates passed — apply it.
        case apply
        /// `renderToken` does not equal the window's session token — the message was
        /// not produced by THIS window's render session (forged/foreign/duplicated
        /// webview). Correlation is checked FIRST.
        case tokenMismatch
        /// `editId` fails the locked bridge token shape (`^[a-z0-9-]{16,128}$` — the
        /// same pattern the render-token factory validates against).
        case malformedEditId
        /// This `editId` was already applied — an idempotent replay; the buffer
        /// already reflects it, so drop and re-render.
        case duplicateEditId
        /// The edit was produced against an older buffer revision — reject silently
        /// (log + re-render the current document; never mutate).
        case staleRevision
        /// Inverted or out-of-bounds line range — reject (defensive: the buffer's own
        /// typed bounds check would also refuse, but nothing may mutate before this).
        case invalidRange
    }

    /// Full `editApplied` gate. Check order is load-bearing: correlation
    /// (renderToken) → idempotency (editId shape, then replay) → staleness
    /// (revision) → bounds — ALL before any buffer mutation.
    static func validate(
        editId: String,
        renderToken: String,
        sessionRenderToken: String,
        appliedEditIds: AppliedEditIDRing,
        editRevision: Int,
        currentRevision: Int,
        startLine: Int,
        endLine: Int,
        lineCount: Int
    ) -> Verdict {
        guard renderToken == sessionRenderToken else { return .tokenMismatch }
        guard RenderRequestFactory.isValidTokenShape(editId) else { return .malformedEditId }
        guard !appliedEditIds.contains(editId) else { return .duplicateEditId }
        return validate(
            editRevision: editRevision,
            currentRevision: currentRevision,
            startLine: startLine,
            endLine: endLine,
            lineCount: lineCount)
    }

    /// Revision + bounds core. Line range is 0-based, end-exclusive, full-document
    /// (contract v2 locked semantics); `startLine == endLine` is an insertion,
    /// `endLine == lineCount` addresses EOF.
    static func validate(
        editRevision: Int,
        currentRevision: Int,
        startLine: Int,
        endLine: Int,
        lineCount: Int
    ) -> Verdict {
        guard editRevision == currentRevision else { return .staleRevision }
        guard startLine >= 0, startLine <= endLine, endLine <= lineCount else {
            return .invalidRange
        }
        return .apply
    }
}
