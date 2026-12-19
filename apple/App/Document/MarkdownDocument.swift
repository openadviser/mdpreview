//
//  MarkdownDocument.swift
//  mdpreview — App/Document
//
//  Classic AppKit NSDocument (v1.1 plan: NOT SwiftUI DocumentGroup) owning the
//  canonical markdown text via `MarkdownTextBuffer` — the single splice engine for
//  block edits. App-only: never compiled into the appex (QL stays hard read-only).
//
//  Decode policy is LOSSLESS (`MarkdownFileEncoding`): the source encoding and BOM
//  are detected at load (BOM-marked UTF-8/UTF-16/UTF-32, the file's
//  `com.apple.TextEncoding` declaration, UTF-8, display-only BOM-less UTF-16/UTF-32
//  in NUL-bearing data, else Windows-1252 / ISO Latin-1), never throwing on
//  malformed input, and saves re-encode in that same encoding with the same BOM — an
//  unedited file round-trips byte for byte. Saves of non-UTF-8 (or declared) files
//  re-write the `com.apple.TextEncoding` declaration the file replacement drops. A
//  save whose text the original encoding cannot represent exactly, whose bytes
//  would not reopen as the same text in the same encoding, or whose source's
//  encoding is ambiguous (`isSaveRefusedForEncoding`), FAILS with a user-facing
//  error rather than writing lossy or mixed-encoding bytes. (Unlike the read-only appex's DocumentLoader,
//  which decodes leniently: the app writes back, so U+FFFD would corrupt the file.)
//  The dominant line ending detected at load is preserved across edits and save.
//
//  `documentRevision` increments on EVERY buffer mutation (load, revert, edit, undo,
//  redo) — it is the authoritative staleness key for web-originated edits, and undo
//  IS a mutation, so it keeps incrementing monotonically.
//
//  Undo: one coarse action per applyBlockEdit, registered on the document's
//  NSUndoManager inside an explicitly closed group so NSDocument's change-count
//  tracking fires synchronously (no runloop turn needed).
//
//  Change counting: NSDocument MAY also count automatically by observing
//  its own undo manager (group close → .changeDone, undo → .changeUndone, redo →
//  .changeRedone) — but that observation is environment-dependent (it does NOT fire
//  in the headless XCTest runner; it does in a plain AppKit process). The explicit
//  counts below therefore stay, with the KINDS matched to the automatic ones: a
//  duplicated count of the SAME kind is sign- and zero-preserving (the count is just
//  2x), so `isDocumentEdited` is correct whether the automatic path fires or not.
//  The one thing that must never happen is a MISMATCHED kind — the old `.changeDone`
//  stamped during redo (instead of `.changeRedone`) trips NSDocument's
//  "new-change-after-undo" truncation and permanently desyncs `isDocumentEdited`
//  across edit→save→undo→redo (locked by MarkdownDocumentTests).
//
//  NOT wired yet (later slices): NSFilePresenter conflict UX — presentedItemDidChange()
//  below is the seam.
//

import AppKit

/// A window controller owning the raw editor's typing undo group. The document's
/// save boundary (`data(ofType:)`) closes the group through this seam —
/// protocol-typed so the headless tests can model the controller without
/// AppKit window plumbing.
protocol TypingUndoGroupOwner: AnyObject {
    /// Close any open typing undo group NOW. The close flushes the debounced
    /// raw-editor text FIRST (every coalescing boundary is a buffer-sync
    /// boundary), so after it returns the document buffer is current.
    func closeTypingUndoGroupAtSaveBoundary()
}

/// A window controller that can settle the web editor's block-edit state (N3). The
/// document's save override asks through this seam BEFORE writing bytes — protocol-
/// typed (like `TypingUndoGroupOwner`) so headless tests can model the controller
/// without AppKit window plumbing.
protocol WebEditSettling: AnyObject {
    /// Ask the web layer to settle any open/in-flight block edit; the completion
    /// receives the structured result: `.settled(.unavailable)` when the web host is
    /// not ready/present (callers proceed permissively, see `SettleEditsOutcome`),
    /// `.callFailed` when the call to a live editor failed (callers fail).
    func settleWebEdits(_ completion: @escaping (SettleEditsCallResult) -> Void)
}

// MARK: - Settle-before-save decision core (N3; pure, headless-tested)

/// Pure decision logic of `MarkdownDocument`'s `save(to:ofType:for:)` override:
/// which operations settle, and what each settle outcome means for the save.
enum SaveSettlePolicy {

    enum Decision: Equatable {
        /// Nothing open / nothing in flight (or no live editor) — write the buffer now.
        case proceed
        /// A commit for `editId` is posted, committing, or applying: write only
        /// once THAT editId's terminal verdict says the buffer holds the edit —
        /// from the recent-terminal ring if it already fired, otherwise by waiting
        /// (bounded) for it.
        case awaitEdit(editId: String)
        /// The settle call to a live editor failed: its edit state is unknown, so
        /// the command fails recoverably instead of writing.
        case callFailed
    }

    /// Only EXPLICIT saves settle. Autosave operations are carved out (plan N3): they
    /// write buffer-canonical bytes — exactly today's behavior — because an autosave
    /// must never block on (or be failed by) the web layer, and losing an unsettled
    /// open edit from an AUTOSAVE snapshot is acceptable where losing it from an
    /// explicit ⌘S is not.
    static func requiresSettle(_ operation: NSDocument.SaveOperationType) -> Bool {
        switch operation {
        case .saveOperation, .saveAsOperation, .saveToOperation:
            return true
        default:
            // .autosaveInPlaceOperation / .autosaveElsewhereOperation /
            // .autosaveAsOperation (+ any future case): carve-out.
            return false
        }
    }

    /// Maps the settle outcome to the save decision. `.unavailable` proceeds: bundle
    /// drift means an old bundle with NO ghost/commit machinery — there is nothing in
    /// flight the buffer could be missing. Every phase of an in-flight commit waits
    /// for its editId's verdict, including `.pending(_, .applying)`: the viewer
    /// reports `.applying` for ANY document push received during a commit (an
    /// independent undo or revert included), so it is not proof that the edit
    /// reached the buffer. Usually the verdict already fired and the ring answers at
    /// once; the ring is also what keeps this wait from false-timing-out when the
    /// verdict landed before the command armed its waiter.
    static func decision(for outcome: SettleEditsOutcome) -> Decision {
        switch outcome {
        case .idle, .cancelled, .unavailable:
            return .proceed
        case .posted(let editId), .pending(let editId, _):
            return .awaitEdit(editId: editId)
        }
    }

    /// `decision(for:)` for a settle call that may have failed.
    static func decision(for result: SettleEditsCallResult) -> Decision {
        switch result {
        case .settled(let outcome):
            return decision(for: outcome)
        case .callFailed:
            return .callFailed
        }
    }

    /// Whether an explicit save/duplicate may write once `verdict` is known: only
    /// when the native buffer holds the edit (applied, or an already-applied replay).
    static func proceeds(after verdict: EditTerminalVerdict) -> Bool {
        verdict.bufferHasEdit
    }
}

/// The host's terminal verdict for one web-originated block edit (`didApplyEdit`).
enum EditTerminalVerdict: String, Equatable {
    /// Spliced into the native buffer.
    case applied
    /// An idempotent replay of an edit the buffer already holds.
    case duplicate
    /// Dropped before mutation (token mismatch, malformed id, stale revision, bad range).
    case rejected
    /// The buffer refused the splice; nothing changed.
    case failed

    /// The native buffer holds the edit's text after this verdict.
    var bufferHasEdit: Bool { self == .applied || self == .duplicate }

    /// Two verdicts for the SAME editId (a replay or a forged copy): once the
    /// buffer holds the edit, a later rejection of a copy cannot take it away.
    func merged(with later: EditTerminalVerdict) -> EditTerminalVerdict {
        bufferHasEdit && !later.bufferHasEdit ? self : later
    }
}

/// Bounded FIFO map of the last few editIds to their terminal verdicts.
struct EditTerminalVerdictRing {
    private var order: [String] = []
    private var verdicts: [String: EditTerminalVerdict] = [:]
    let capacity: Int

    init(capacity: Int = 8) {
        self.capacity = max(1, capacity)
    }

    func verdict(for editId: String) -> EditTerminalVerdict? {
        verdicts[editId]
    }

    mutating func record(_ editId: String, verdict: EditTerminalVerdict) {
        if let existing = verdicts[editId] {
            verdicts[editId] = existing.merged(with: verdict)
            return
        }
        order.append(editId)
        verdicts[editId] = verdict
        if order.count > capacity {
            verdicts.removeValue(forKey: order.removeFirst())
        }
    }
}

/// One-slot terminal-outcome mailbox for the settle-before-save wait.
/// ORDERING HAZARD it exists for: the `editApplied` receipt (→ terminal verdict) can
/// land BEFORE the `settleEdits` promise resolves with the editId to wait on. The
/// waiter is therefore armed UNKEYED first; an early terminal event is RECORDED (one
/// slot, last-write-wins — the settle-bound edit is always the most recent commit),
/// not dropped; `bind` then reports whether the recorded event already satisfies it.
struct EditTerminalMailbox: Equatable {
    /// The editId the save is waiting on (nil until `settleEdits` resolves).
    private(set) var boundEditId: String?
    /// The most recent terminal editId seen while armed (the one slot).
    private(set) var lastTerminalEditId: String?
    /// The verdict recorded with `lastTerminalEditId`.
    private(set) var lastTerminalVerdict: EditTerminalVerdict?

    /// A terminal verdict (applied | rejected | duplicate | failed — ALL terminal:
    /// the wait is over either way) was handed down for `editId`. Returns the
    /// verdict when it resolves the BOUND waiter, else nil. The caller decides
    /// what the verdict means (`SaveSettlePolicy.proceeds(after:)`).
    mutating func recordTerminal(editId: String, verdict: EditTerminalVerdict) -> EditTerminalVerdict? {
        if lastTerminalEditId == editId, let existing = lastTerminalVerdict {
            lastTerminalVerdict = existing.merged(with: verdict)
        } else {
            lastTerminalVerdict = verdict
        }
        lastTerminalEditId = editId
        return boundEditId == editId ? lastTerminalVerdict : nil
    }

    /// Binds the editId `settleEdits` resolved with. Returns the verdict of an
    /// EARLY terminal already recorded for exactly this id, else nil (keep waiting).
    mutating func bind(editId: String) -> EditTerminalVerdict? {
        boundEditId = editId
        return lastTerminalEditId == editId ? lastTerminalVerdict : nil
    }
}

final class MarkdownDocument: NSDocument {

    /// Canonical text + line index. Mutate only via `applyBlockEdit` / read / revert.
    private(set) var buffer = MarkdownTextBuffer(text: "")
    /// Bumped on every buffer mutation; authoritative reject key for stale edits.
    private(set) var documentRevision = 0

    /// Source encoding + BOM detected by the last read; every save re-encodes with it.
    private(set) var fileEncoding = MarkdownFileEncoding.utf8

    var markdownText: String { buffer.text }

    /// Every save of this document fails because its source encoding is ambiguous
    /// (`MarkdownFileEncoding.refusesWrites`); the editing surfaces stay read-only.
    var isSaveRefusedForEncoding: Bool { fileEncoding.refusesWrites }

    /// User-facing explanation for `isSaveRefusedForEncoding`, matching the save
    /// error's wording.
    var saveRefusalExplanation: String { MarkdownFileEncoding.undeterminedEncodingExplanation }
    var lineEnding: MarkdownTextBuffer.LineEnding { buffer.lineEnding }

    override class var autosavesInPlace: Bool { true }

    override init() {
        super.init()
        // Explicit undo groups only: one coarse, deterministic top-level group per
        // applyBlockEdit — never merged by the runloop's implicit event group.
        // NOTE for the NSTextView slice (M2a): registrations outside an explicit
        // group now raise; the raw-source editor must open groups (or revisit this).
        undoManager?.groupsByEvent = false
    }

    // MARK: - I/O

    /// The last read came from a file carrying a usable `com.apple.TextEncoding`
    /// declaration; saves keep the file declared (see `writeSafely`).
    private var sourceDeclaredEncoding = false

    /// File reads (open and revert): the file's `com.apple.TextEncoding` extended
    /// attribute, when present, informs the decode (see `MarkdownFileEncoding`).
    override func read(from url: URL, ofType typeName: String) throws {
        let data = try Data(contentsOf: url)
        let declared = MarkdownFileEncoding.declaredEncoding(ofFileAt: url)
        load(MarkdownFileEncoding.decode(data, declaredEncoding: declared))
        sourceDeclaredEncoding = declared != nil
    }

    override func read(from data: Data, ofType typeName: String) throws {
        load(MarkdownFileEncoding.decode(data))
        sourceDeclaredEncoding = false
    }

    /// Every write (Save, Save As/To, autosave in place or elsewhere, Duplicate's
    /// temporary copy) replaces the file, which drops its extended attributes. When
    /// the bytes are not plain UTF-8, or the source was declared, re-declare the
    /// encoding actually written, so the next read decodes it the same way (BOM-less
    /// UTF-16 byte order, Mac OS Roman versus Windows-1252, ...). `write(to:...)`
    /// already declared the temporary file; this repeats it on the final URL as a
    /// best-effort safeguard.
    /// `writeSafely` writes the new contents to a temporary file here, then
    /// replaces the original with it; the replacement keeps the NEW file's
    /// extended attributes. Declare the encoding on that temporary file, so the
    /// declaration is in place the moment the file is replaced. If the file system
    /// refuses the attribute and the bytes would not reopen as this text, encoding
    /// and writability without it, fail the save before the original is touched.
    override func write(
        to url: URL, ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType, originalContentsURL: URL?
    ) throws {
        try super.write(
            to: url, ofType: typeName, for: saveOperation, originalContentsURL: originalContentsURL)
        guard fileEncoding.declaresOnSave(sourceDeclared: sourceDeclaredEncoding),
              !recordDeclaration(at: url) else { return }
        let written = try Data(contentsOf: url)
        if !fileEncoding.reopensWithoutDeclaration(written, as: buffer.text) {
            throw fileEncoding.declarationNotRecordedError()
        }
    }

    override func writeSafely(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType
    ) throws {
        try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
        if fileEncoding.declaresOnSave(sourceDeclared: sourceDeclaredEncoding) {
            recordDeclaration(at: url)
        }
    }

    /// Test seam: replaces the `com.apple.TextEncoding` writer, to simulate a
    /// volume that refuses extended attributes. Returns whether it was written.
    var declarationWriterForTesting: ((MarkdownFileEncoding, URL) -> Bool)?

    @discardableResult
    private func recordDeclaration(at url: URL) -> Bool {
        if let writer = declarationWriterForTesting { return writer(fileEncoding, url) }
        return fileEncoding.writeDeclaration(toFileAt: url)
    }

    private func load(_ decoded: (text: String, encoding: MarkdownFileEncoding)) {
        fileEncoding = decoded.encoding
        buffer = MarkdownTextBuffer(text: decoded.text)
        documentRevision += 1
    }

    override func data(ofType typeName: String) throws -> Data {
        // Save boundary: CLOSE the typing undo group FIRST — the
        // close flushes any DEBOUNCED raw-editor text (the raw-editor scale guard defers
        // the full buffer rebuild to coalescing boundaries; producing file data is
        // one) — THEN read the buffer. Closing here, INSIDE the save operation, is
        // also the change-count guard: in production AppKit the group close fires
        // NSDocument's automatic `.changeDone` observation (it does NOT fire in
        // the headless runner — see the change-counting header note) BEFORE the
        // save's own `.changeCleared`, which absorbs it; the later typing-idle
        // close then finds the group already closed (no-op) and can never re-dirty
        // a just-saved document. A save mid-typing-burst simply ends the burst's
        // undo step at the moment the bytes were captured.
        closeTypingUndoGroupsAtSaveBoundary()
        // Original encoding + BOM; throws (failing the save, nothing written) when
        // the edited text is not representable in it, or when the bytes plus the
        // declaration `writeSafely` adds would not reopen as this text, in this
        // encoding, writable (the encoder's save backstop).
        return try fileEncoding.encode(buffer.text, sourceDeclared: sourceDeclaredEncoding)
    }

    /// Asks every window controller to close its typing undo group (which flushes
    /// debounced raw-editor text into the buffer). No-op when nothing is open or
    /// pending; headless documents have no controllers.
    private func closeTypingUndoGroupsAtSaveBoundary() {
        for controller in windowControllers {
            (controller as? TypingUndoGroupOwner)?.closeTypingUndoGroupAtSaveBoundary()
        }
    }

    // MARK: - Settle-before-save (N3; completion-chained — NEVER runloop-spin)

    /// Ceiling on the wait for the settled edit's terminal verdict. Sized by the plan
    /// (~500 ms + the reconverge p99 sizing) with headroom: the verdict path is
    /// receipt → validate → splice, all main-thread-local once the message arrives.
    static let saveSettleTimeout: TimeInterval = 1.5

    /// Bounded ring of the LAST few editIds whose terminal verdict was handed down —
    /// fed by `noteEditReachedTerminalState` REGARDLESS of mailbox state, unlike the
    /// mailbox itself (which only exists while a save is parked).
    /// Closes the false-timeout window: a save/detach that settles to
    /// `.posted`/`.pending(.committing)` for an editId whose verdict ALREADY fired
    /// (before the waiter armed) consults this ring instead of waiting forever.
    /// Each id keeps its VERDICT: Save and Duplicate proceed only for verdicts whose
    /// buffer holds the edit. 8 slots is generous — the single-mutable-edit
    /// invariant means at most one commit cycle is ever in flight, so the
    /// settle-bound id is always among the most recent.
    private var recentTerminalVerdicts = EditTerminalVerdictRing(capacity: 8)

    /// Ring lookup for the controller's settled-detach waiter, which only needs to
    /// know that the verdict landed (a detach writes no bytes).
    func editReachedTerminalStateRecently(_ editId: String) -> Bool {
        recentTerminalVerdicts.verdict(for: editId) != nil
    }

    /// How a parked explicit save or Duplicate ends.
    private enum CommandSettleResult {
        /// The buffer holds every settled edit: write / copy it.
        case proceed
        /// The settled edit's verdict was rejected / failed.
        case notApplied
        /// No verdict within `saveSettleTimeout`.
        case timedOut
        /// The settle call to a live editor failed.
        case callFailed
    }

    private static func settleResult(after verdict: EditTerminalVerdict) -> CommandSettleResult {
        SaveSettlePolicy.proceeds(after: verdict) ? .proceed : .notApplied
    }

    /// Non-nil while an explicit save is parked behind a settle. Each save gets a
    /// fresh token; the settle reply, the terminal-verdict release and the timer
    /// all carry it, so a late reply to an earlier (timed-out) save never resolves
    /// the current one.
    private var saveSettleToken: UUID?
    /// The parked save's terminal mailbox (armed before the settle call).
    private var saveSettleMailbox: EditTerminalMailbox?
    private var saveSettleTimer: Timer?
    /// The parked save's single completion; cleared before it runs.
    private var saveSettleCompletion: ((CommandSettleResult) -> Void)?

    /// AppKit's saveDocument: starts a serialized document activity. Waiting
    /// until save(to:) to commit an open block can deadlock: registering the
    /// block's undo needs that same activity. Settle before entering AppKit.
    override func save(_ sender: Any?) {
        closeTypingUndoGroupsAtSaveBoundary()
        settleBeforeSaveOrClose { error in
            if let error {
                self.showSaveFailure(error)
            } else {
                // Let AppKit finish processing the edit's change notification.
                DispatchQueue.main.async { super.save(sender) }
            }
        }
    }

    /// Explicit writes (including direct Save As / Save To) settle the web editor so
    /// the written bytes include an open/in-flight block edit. Flow (all completion-
    /// chained on the main runloop):
    ///   1. ARM the unkeyed terminal waiter + one-slot mailbox FIRST
    ///      (`didApplyEdit` may land before `settleEdits` resolves; the early terminal
    ///      is recorded, never dropped), plus the bounded timeout, all under a fresh
    ///      per-save token.
    ///   2. Ask the window controller to `settleEdits()`.
    ///   3. `.idle`/`.cancelled`/`.unavailable` → `super.save`.
    ///      `.posted`/`.pending` (either phase) → consult the recent-terminal ring,
    ///      then bind that editId; resolve when its terminal verdict is fed via
    ///      `noteEditReachedTerminalState` — or immediately if it already was (ring
    ///      hit / early mailbox record). Applied / duplicate proceed; rejected /
    ///      failed FAIL the save (the buffer never received the edit).
    ///      A failed settle call FAILS the save (the editor's state is unknown).
    ///   4. TIMEOUT → FAIL the save with a recoverable error: an
    ///      explicit ⌘S must NEVER silently write pre-edit bytes; the web ghost's own
    ///      bounded restore reconverges the editor, and the user simply retries.
    /// A second explicit save while one is parked fails at once ("already in
    /// progress") and writes nothing. Autosaves bypass all of this (see
    /// `SaveSettlePolicy.requiresSettle`).
    override func save(
        to url: URL,
        ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping (Error?) -> Void
    ) {
        guard SaveSettlePolicy.requiresSettle(saveOperation) else {
            // Autosave carve-out: buffer-canonical bytes, today's behavior, never
            // blocked on (or failed by) the web layer.
            super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
            return
        }
        settleBeforeSaveOrClose { [weak self] error in
            if let error {
                completionHandler(error)
            } else {
                self?.performSuperSave(
                    to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
            }
        }
    }

    /// AppKit decides whether to autosave *before* windowWillClose. At that
    /// point the only change may still be in a textarea or a typing undo group.
    override func canClose(
        withDelegate delegate: Any, shouldClose selector: Selector?, contextInfo: UnsafeMutableRawPointer?
    ) {
        closeTypingUndoGroupsAtSaveBoundary()
        settleBeforeSaveOrClose { error in
            guard let error else {
                // Reentering AppKit inside the edit callback can block on
                // the document activity triggered by its undo registration.
                DispatchQueue.main.async {
                    super.canClose(withDelegate: delegate, shouldClose: selector, contextInfo: contextInfo)
                }
                return
            }
            // NSDocument's delegate API requires an explicit NO on cancellation.
            // Its three-argument selector cannot be called with NSObject.perform.
            if let selector, let receiver = delegate as? NSObject,
               let implementation = receiver.method(for: selector) {
                typealias Reply = @convention(c) (AnyObject, Selector, NSDocument, ObjCBool, UnsafeMutableRawPointer?) -> Void
                unsafeBitCast(implementation, to: Reply.self)(receiver, selector, self, false, contextInfo)
            }
            self.showSaveFailure(error)
        }
    }

    private func showSaveFailure(_ error: Error) {
        if let window = windowForSheet, window.attachedSheet == nil {
            NSAlert(error: error).beginSheetModal(for: window)
        }
    }

    private func settleBeforeSaveOrClose(_ completionHandler: @escaping (Error?) -> Void) {
        guard saveSettleToken == nil else {
            // Overlapping explicit save: never write behind (or instead of) the
            // parked one, and never clobber its waiter. Checked before the
            // controller lookup: the parked save's controller may since have gone.
            completionHandler(Self.saveInProgressError())
            return
        }
        guard let settler = windowControllers.compactMap({ $0 as? WebEditSettling }).first else {
            // No settling controller (headless document, web bundle missing) —
            // nothing web-side to wait on.
            completionHandler(nil)
            return
        }

        // (1) Arm FIRST — before settleEdits can possibly resolve or an early
        // editApplied verdict can land.
        let token = UUID()
        saveSettleToken = token
        saveSettleMailbox = EditTerminalMailbox()
        saveSettleCompletion = { result in
            switch result {
            case .proceed:
                completionHandler(nil)
            case .notApplied:
                completionHandler(Self.editNotAppliedError(duplicating: false))
            case .timedOut:
                completionHandler(Self.saveSettleTimeoutError())
            case .callFailed:
                completionHandler(Self.settleCallFailedError(duplicating: false))
            }
        }
        saveSettleTimer = Timer.scheduledTimer(
            withTimeInterval: Self.saveSettleTimeout, repeats: false
        ) { [weak self] _ in
            // (4) Timeout → FAIL (never pre-edit bytes on an explicit save).
            self?.resolveParkedSave(token: token, .timedOut)
        }

        // (2) Settle. A reply for any other save (an earlier one that already
        // timed out) fails the token check.
        settler.settleWebEdits { [weak self] result in
            guard let self, self.saveSettleToken == token else { return }
            switch SaveSettlePolicy.decision(for: result) {
            case .proceed:
                self.resolveParkedSave(token: token, .proceed)
            case .callFailed:
                self.resolveParkedSave(token: token, .callFailed)
            case .awaitEdit(let editId):
                // (3) Ring FIRST: the verdict may have fired BEFORE
                // this save armed its mailbox at all (save issued after native
                // applied the edit but before the web cycle finished reporting
                // pending) — the mailbox alone would park forever and false-timeout.
                // Then bind: an early terminal recorded WHILE armed also satisfies.
                if let verdict = self.recentTerminalVerdicts.verdict(for: editId)
                    ?? self.saveSettleMailbox?.bind(editId: editId) {
                    self.resolveParkedSave(token: token, Self.settleResult(after: verdict))
                }
            }
        }
    }

    /// Terminal-verdict feed (N3): the window controller's `didApplyEdit` verdict
    /// path calls this for EVERY terminal outcome (applied | rejected | duplicate |
    /// failed). ALWAYS records into the recent-terminal ring (a
    /// verdict landing while NO save is parked must still resolve a save that
    /// settles moments later), then resolves a parked save or Duplicate waiting on
    /// exactly this editId; records it in the one-slot mailbox otherwise (the
    /// settle resolution may still be in flight).
    func noteEditReachedTerminalState(editId: String, verdict: EditTerminalVerdict) {
        recentTerminalVerdicts.record(editId, verdict: verdict)
        if duplicateAwaitedEditId == editId,
           let resolved = recentTerminalVerdicts.verdict(for: editId) {
            resolvePendingDuplicate(Self.settleResult(after: resolved))
        }
        guard let token = saveSettleToken else { return }
        if let resolved = saveSettleMailbox?.recordTerminal(editId: editId, verdict: verdict) {
            resolveParkedSave(token: token, Self.settleResult(after: resolved))
        }
    }

    /// Completes the parked save identified by `token` once; any call for another
    /// (finished or timed-out) save, and every later call, is a no-op. A failure
    /// leaves the document dirty and the file on disk untouched.
    private func resolveParkedSave(token: UUID, _ result: CommandSettleResult) {
        guard saveSettleToken == token, let completion = saveSettleCompletion else { return }
        clearSaveSettleWait()
        completion(result)
    }

    /// `super.save` is unreachable from an escaping closure — funnel through a method.
    private func performSuperSave(
        to url: URL,
        ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType,
        completionHandler: @escaping (Error?) -> Void
    ) {
        super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
    }

    private func clearSaveSettleWait() {
        saveSettleTimer?.invalidate()
        saveSettleTimer = nil
        saveSettleToken = nil
        saveSettleMailbox = nil
        saveSettleCompletion = nil
    }

    /// Recoverable (retry-able) failure: the settle wait timed out — the web layer
    /// never delivered the committed edit's terminal verdict. The document stays
    /// dirty; the ghost's bounded restore reconverges the web state; the user saves
    /// again.
    private static func saveSettleTimeoutError() -> NSError {
        NSError(
            domain: "com.openadviser.mdpreview.document",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "The document couldn't be saved because a block edit was still being applied.",
                NSLocalizedRecoverySuggestionErrorKey:
                    "Try saving again in a moment.",
            ])
    }

    /// Recoverable failure: the host rejected (stale, foreign, out of range) or
    /// could not splice the settled block edit, so the buffer lacks its text. The
    /// command stops instead of writing (or copying) the document without it.
    static func editNotAppliedError(duplicating: Bool) -> NSError {
        NSError(
            domain: "com.openadviser.mdpreview.document",
            code: duplicating ? 4 : 3,
            userInfo: [
                NSLocalizedDescriptionKey: duplicating
                    ? "The document couldn't be duplicated because your last block edit couldn't be applied."
                    : "The document couldn't be saved because your last block edit couldn't be applied.",
                NSLocalizedFailureReasonErrorKey:
                    "The edit no longer matched the document, so it was discarded.",
                NSLocalizedRecoverySuggestionErrorKey: duplicating
                    ? "The block now shows the document's current text. Make the edit again, then duplicate."
                    : "The block now shows the document's current text. Make the edit again, then save. The file on disk has not been changed.",
            ])
    }

    /// Recoverable failure: the settle call to the live web editor failed, so it is
    /// unknown whether an open or in-flight block edit reached the buffer.
    static func settleCallFailedError(duplicating: Bool) -> NSError {
        NSError(
            domain: "com.openadviser.mdpreview.document",
            code: duplicating ? 6 : 5,
            userInfo: [
                NSLocalizedDescriptionKey: duplicating
                    ? "The document couldn't be duplicated because the editor didn't confirm your last block edit."
                    : "The document couldn't be saved because the editor didn't confirm your last block edit.",
                NSLocalizedRecoverySuggestionErrorKey: duplicating
                    ? "Try duplicating again in a moment."
                    : "Try saving again in a moment. The file on disk has not been changed.",
            ])
    }

    /// Recoverable failure: an explicit save arrived while another was still
    /// waiting for the editor. Nothing was written.
    static func saveInProgressError() -> NSError {
        NSError(
            domain: "com.openadviser.mdpreview.document",
            code: 7,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "The document couldn't be saved because a save is already in progress.",
                NSLocalizedRecoverySuggestionErrorKey:
                    "Wait for the current save to finish, then save again if needed.",
            ])
    }

    // MARK: - Settle-before-duplicate

    /// Test seams: replace the final AppKit duplicate and the error sheet so the
    /// settle logic can run headless. Nil in the app.
    var duplicateExecutorForTesting: ((Any?) -> Void)?
    var duplicateFailurePresenterForTesting: ((NSError) -> Void)?
    var duplicateRefusalForTesting: (() -> Void)?

    /// Non-nil while a Duplicate is parked behind a settle. Each invocation gets a
    /// fresh token: a settle reply from an earlier invocation never resolves it.
    private var duplicateSettleToken: UUID?
    /// The editId the parked Duplicate waits on (nil until the settle resolves).
    private var duplicateAwaitedEditId: String?
    private var duplicateSettleTimer: Timer?
    /// The parked Duplicate's single completion; cleared before it runs.
    private var duplicateSettleCompletion: ((CommandSettleResult) -> Void)?

    /// Duplicate (⇧⌘S) copies the native buffer through `duplicateAndReturnError`,
    /// which never reaches `save(to:ofType:for:)`, so it would skip the
    /// settle-before-save step and copy pre-edit text while a block edit is still
    /// committing. Settle first with the same policy as an explicit save, wait for
    /// the edit's terminal verdict, then duplicate (a failed settle call refuses the
    /// copy). One deadline
    /// (`saveSettleTimeout`) is armed BEFORE the web layer is asked, so a stalled
    /// settle reply also times out. The command completes exactly once: late
    /// replies are ignored, and a second Duplicate while one is parked is refused
    /// with a beep. On timeout, or when the edit was rejected, the copy is refused
    /// rather than made from text that lacks the user's edit.
    override func duplicate(_ sender: Any?) {
        guard duplicateSettleToken == nil else {
            if let refuse = duplicateRefusalForTesting { refuse() } else { NSSound.beep() }
            return
        }
        guard let settler = windowControllers.compactMap({ $0 as? WebEditSettling }).first else {
            performSuperDuplicate(sender)
            return
        }
        let token = UUID()
        duplicateSettleToken = token
        duplicateSettleCompletion = { [weak self] result in
            guard let self else { return }
            switch result {
            case .proceed:
                self.performSuperDuplicate(sender)
            case .notApplied:
                self.presentDuplicateFailure(Self.editNotAppliedError(duplicating: true))
            case .timedOut:
                self.presentDuplicateFailure(Self.duplicateSettleTimeoutError())
            case .callFailed:
                self.presentDuplicateFailure(Self.settleCallFailedError(duplicating: true))
            }
        }
        duplicateSettleTimer = Timer.scheduledTimer(
            withTimeInterval: Self.saveSettleTimeout, repeats: false
        ) { [weak self] _ in
            self?.resolvePendingDuplicate(.timedOut)
        }
        settler.settleWebEdits { [weak self] result in
            guard let self, self.duplicateSettleToken == token else { return }
            switch SaveSettlePolicy.decision(for: result) {
            case .proceed:
                self.resolvePendingDuplicate(.proceed)
            case .callFailed:
                self.resolvePendingDuplicate(.callFailed)
            case .awaitEdit(let editId):
                if let verdict = self.recentTerminalVerdicts.verdict(for: editId) {
                    self.resolvePendingDuplicate(Self.settleResult(after: verdict))
                } else {
                    // `noteEditReachedTerminalState` resolves it, or the deadline.
                    self.duplicateAwaitedEditId = editId
                }
            }
        }
    }

    /// Completes the parked Duplicate once; every later call is a no-op.
    private func resolvePendingDuplicate(_ result: CommandSettleResult) {
        guard let completion = duplicateSettleCompletion else { return }
        duplicateSettleCompletion = nil
        duplicateSettleToken = nil
        duplicateAwaitedEditId = nil
        duplicateSettleTimer?.invalidate()
        duplicateSettleTimer = nil
        completion(result)
    }

    private func presentDuplicateFailure(_ error: NSError) {
        if let present = duplicateFailurePresenterForTesting {
            present(error)
        } else {
            presentError(error)
        }
    }

    /// `super.duplicate` is unreachable from an escaping closure.
    private func performSuperDuplicate(_ sender: Any?) {
        if let execute = duplicateExecutorForTesting {
            execute(sender)
        } else {
            super.duplicate(sender)
        }
    }

    private static func duplicateSettleTimeoutError() -> NSError {
        NSError(
            domain: "com.openadviser.mdpreview.document",
            code: 2,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "The document couldn't be duplicated because a block edit was still being applied.",
                NSLocalizedRecoverySuggestionErrorKey:
                    "Try duplicating again in a moment.",
            ])
    }

    override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        try super.revert(toContentsOf: url, ofType: typeName)
        // Externally replaced content invalidates the in-memory edit stack.
        undoManager?.removeAllActions()
        notifyWindowControllersBufferReplaced()
    }

    override func presentedItemDidChange() {
        // Seam for the external-change/conflict UX slice (reload-or-conflict decision
        // lands here); full NSFilePresenter handling is a later M1b milestone.
        super.presentedItemDidChange()
    }

    override func makeWindowControllers() {
        // `addWindowController` sets the controller's `document`, which kicks off the
        // web host + initial render (see DocumentWindowController.document.didSet).
        addWindowController(DocumentWindowController())
    }

    // MARK: - Block edits

    /// Splices replacement text over 0-based end-exclusive [startLine, endLine).
    /// Validates bounds BEFORE any mutation (typed `MarkdownTextBuffer.EditError`);
    /// on success bumps `documentRevision` and registers one coarse undo action.
    func applyBlockEdit(startLine: Int, endLine: Int, text: String) throws {
        let previous = buffer
        try buffer.replaceLines(from: startLine, to: endLine, with: text)
        documentRevision += 1
        registerBlockEditUndo(restoring: previous)
        // Explicit count, same kind as the automatic group-close count would use —
        // correct at 1x (headless, where the automatic path does not fire) and at
        // 2x (see the change-counting header note).
        updateChangeCount(.changeDone)
    }

    /// Raw-source editor write-through (editing+source surface). The NSTextView has
    /// ALREADY registered the typing undo on this document's shared NSUndoManager
    /// (inside the window controller's explicit typing group), so this only replaces
    /// the buffer and bumps the revision — no undo registration, no explicit change
    /// count (NSDocument tracks the typing via the undo group's close notification).
    ///
    /// DEBOUNCED: the controller no longer calls this per keystroke — the
    /// full `MarkdownTextBuffer` rebuild runs at coalescing boundaries only (typing
    /// pause / focus loss / surface switch / undo-redo boundary / save / render /
    /// block-edit validation). `documentRevision` therefore increments exactly when
    /// the BUFFER changes — still strictly monotonic, and every consumer path
    /// (editApplied validation, applyDocumentText push, `data(ofType:)`) flushes
    /// FIRST, so no revision-carrying message ever precedes its bump.
    func syncEditorText(_ text: String) {
        // Swift String equality would silently discard a normalization-only edit.
        guard !text.utf8.elementsEqual(buffer.text.utf8) else { return }
        buffer = MarkdownTextBuffer(text: text)
        documentRevision += 1
    }

    private func registerBlockEditUndo(restoring previous: MarkdownTextBuffer) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { document in
            document.restore(previous)
        }
        undoManager.setActionName(NSLocalizedString("Edit Block", comment: "undo action"))
        undoManager.endUndoGrouping()
    }

    /// Undo/redo restore path. Revision still increments: undo is a mutation.
    private func restore(_ previous: MarkdownTextBuffer) {
        let current = buffer
        undoManager?.registerUndo(withTarget: self) { document in
            document.restore(current)
        }
        buffer = previous
        documentRevision += 1
        // The KIND must mirror the pass this runs in: `.changeRedone` on
        // redo — the old `.changeDone` here read as a NEW change after undos and
        // left `isDocumentEdited` stuck true across edit→save→undo→redo.
        updateChangeCount(undoManager?.isRedoing == true ? .changeRedone : .changeUndone)
        notifyWindowControllersBufferReplaced()
    }

    /// The buffer changed via a path the editor did NOT drive (block-edit undo/redo,
    /// external revert) — window controllers refresh both surfaces. Headless documents
    /// (tests) simply have no controllers.
    private func notifyWindowControllersBufferReplaced() {
        for controller in windowControllers {
            (controller as? DocumentWindowController)?.documentBufferDidChangeExternally()
        }
    }
}
