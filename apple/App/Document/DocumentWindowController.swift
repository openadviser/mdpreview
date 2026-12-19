//
//  DocumentWindowController.swift
//  mdpreview — App/Document
//
//  The real document window (v1.1 M1b): a WebPreviewHost-backed WKWebView (FULL
//  hardening — CSP + no-network rule list + mdpreview-asset: handler + link
//  interception, shared with the appex) plus a native raw-source NSTextView, swapped
//  by `DocumentViewPolicy.contentHost(for:)`. Native chrome (two segmented controls)
//  drives the orthogonal ViewState; the web toolbar is capability-suppressed
//  (webToolbar=false).
//
//  Delegate split (plan, "Shared infrastructure"): WebPreviewHost stays
//  extension-API-only; THIS delegate may use NSWorkspace (the appex's delegate uses
//  extensionContext.open instead).
//
//  Undo (plan: ONE NSUndoManager — the document's): MarkdownDocument sets
//  `groupsByEvent = false`, so NSTextView typing registrations MUST run inside an
//  explicitly opened group. The controller opens a typing group lazily on the first
//  keystroke and closes it on a coalescing boundary: a ~1 s typing pause, end of
//  editing (focus loss), any surface switch, an undo/redo boundary (the manager's
//  willUndo/willRedo notifications), or a web-originated block edit — calling
//  `breakUndoCoalescing()` at every close so NSTextView never amends a registration
//  inside an already-closed group. `endUndoGrouping` is guarded on `groupingLevel`
//  because `undo()` at level 1 closes the open group itself; the mirror flag is
//  HEALED against exactly that desync before every open (TypingUndoCoalescing).
//  Manual QA: type in the raw editor, hit Cmd-Z mid-burst (within 1 s),
//  keep typing, Cmd-Z again — no NSInternalInconsistencyException, one step per
//  burst.
//
//  Re-render policy: NEVER per keystroke. Typing marks the editor text pending; the
//  full MarkdownTextBuffer rebuild (+ revision bump — it is the staleness key) is
//  DEBOUNCED to the same coalescing boundaries as the undo group close, plus every
//  consumer boundary: save (data(ofType:) hooks back in), any applyDocumentText
//  push, any full render, and editApplied validation. The webview only
//  receives `applyDocumentText` when a web surface is (about to become) visible.
//

import AppKit
import WebKit

final class DocumentWindowController: NSWindowController {

    // MARK: - State

    private var markdownDocument: MarkdownDocument? { document as? MarkdownDocument }

    private var viewState: ViewState
    private var currentContentHost: DocumentContentHost?
    /// The ViewState most recently APPLIED (installed) — i.e. the view any new
    /// `applyViewState` is LEAVING. Feeds the pure `needsSettleBeforeDetach`
    /// decision (P0.3); nil until the first apply (nothing attached yet).
    private var appliedViewState: ViewState?

    private var host: WebPreviewHost?
    private var assetResolver: AssetResolver?
    /// One authority token per window session — the AssetResolver is bound to it at
    /// host creation, so every render from this window reuses it (a fresh token would
    /// orphan `mdpreview-asset:` URLs minted by earlier renders).
    private let sessionRenderToken = RenderRequestFactory.makeRenderToken()

    private var hostReady = false
    /// Buffer changed while no web surface was visible; flush before showing one.
    private var webDocumentDirty = false

    private var typingUndoGroupOpen = false
    private var typingIdleTimer: Timer?
    /// Typing-pause boundary that closes the current undo group (one undo step per
    /// burst of typing, mirroring AppKit's own coalescing granularity).
    private static let typingIdleInterval: TimeInterval = 1.0
    /// Belt-and-suspenders: the document undo manager's willUndo/willRedo
    /// notifications close the typing group so the mirror flag can never straddle an
    /// undo/redo pass.
    private var undoBoundaryObservers: [NSObjectProtocol] = []

    /// The editor text changed but the canonical buffer rebuild is debounced;
    /// `flushPendingEditorText()` reconciles at every coalescing/consumer
    /// boundary.
    private var pendingEditorSync = false

    /// Idempotency window for web-originated block edits: successfully
    /// applied editIds; replays are rejected before any validation/mutation.
    private var appliedEditIds = AppliedEditIDRing(capacity: 64)

    /// P0.7 ⌘Z routing: pure event-driven busy state (open mutable web edit OR a
    /// commit's apply cycle in flight). While busy the window returns NO undo manager
    /// (see windowWillReturnUndoManager); all transitions live in the tracker —
    /// the controller only owns the bounded escape-hatch timer below.
    private var webEditBusy = WebEditBusyTracker()
    private var webEditBusyTimer: Timer?
    /// Escape hatch: a failed/never-arriving render must not leave ⌘Z dead (P0.7 d).
    private static let webEditBusyTimeout: TimeInterval = 10

    /// P0.5: a web-originated commit landed while the native editor was HIDDEN — the
    /// NSTextView rebuild is deferred to applyViewState's .sourceEditor branch
    /// (rebuilding a hidden text view per commit was the M3 waste).
    private var editorNeedsRefresh = false

    /// P0.3 settle-before-detach bookkeeping: a monotonically bumped generation pairs
    /// each pending detach with exactly one continuation — settle completion, the
    /// awaited edit's terminal verdict, OR the bounded fallback timer;
    /// whichever runs first consumes the generation, so a dead bridge can't wedge the
    /// surface swap and a late completion can't double-install (or install after the
    /// user switched back).
    private var detachSettleGeneration = 0
    private var detachSettleTimer: Timer?
    private static let detachSettleTimeout: TimeInterval = 1.0
    /// Non-nil while a settled detach is parked on an in-flight
    /// commit's terminal verdict (settle resolved `.posted`/`.pending`
    /// — per the P0.8 contract those are NOT terminal; the webview must stay
    /// attached until `didApplyEdit` hands down the editId's verdict).
    private var detachAwaitedEditId: String?

    /// Render-generation serial: bumped for EVERY native-issued
    /// render/applyDocumentText push; `didApplyEdit` reports the reconverge push's
    /// serial to the busy tracker so the rendered handshake can be KEYED to it.
    private var issuedRenderGeneration = 0
    /// Handshake serial: rendered handshakes consume native-issued pushes IN ORDER
    /// (one `rendered` per render/apply push, success or fallback — FIFO bridge), so
    /// each `didRenderHeight` is the completion of the (completed+1)-th push. A
    /// miscount (e.g. a validation-rejected applyDocumentText emits only an error)
    /// is conservative: completed LAGS issued, so a keyed clear can only be delayed
    /// (bounded by the busy timer), never issued early.
    private var completedRenderGeneration = 0

    /// One coordinator per window: save panel → pipeline → warnings sheet (M2b).
    private lazy var exportCoordinator = ExportCoordinator()

    // MARK: - Views

    private let chromeBar = NSStackView()
    private var interactionControl: NSSegmentedControl!
    private var surfaceControl: NSSegmentedControl!
    private let contentContainer = NSView()

    private lazy var editorScrollView: NSScrollView = {
        let scroll = NSTextView.scrollableTextView()
        let textView = scroll.documentView as! NSTextView
        scroll.hasVerticalScroller = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        // Markdown is source text: no smart substitutions of any kind.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.delegate = self
        return scroll
    }()

    private var editorTextView: NSTextView? {
        editorScrollView.documentView as? NSTextView
    }

    /// Non-modal read-only notice, shown above the content area. Its text comes from
    /// `DocumentViewPolicy.readOnlyNotice`: the raw editor over the byte cap, or a
    /// document whose saves are all refused for its encoding once the user tries to
    /// enter Edit (see `updateReadOnlyNotice`).
    private let readOnlyNoticeLabel: NSTextField = {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        // A11y (M3): the wrapping label is already a VoiceOver static text carrying
        // the notice; identifiers make the bar findable by UI automation.
        label.setAccessibilityIdentifier("mdpreview.editor.readOnlyNotice.text")
        return label
    }()

    private lazy var readOnlyNoticeBar: NSView = {
        let bar = NSView()
        bar.setAccessibilityIdentifier("mdpreview.editor.readOnlyNotice")
        bar.addSubview(readOnlyNoticeLabel)
        NSLayoutConstraint.activate([
            readOnlyNoticeLabel.topAnchor.constraint(equalTo: bar.topAnchor, constant: 6),
            readOnlyNoticeLabel.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -6),
            readOnlyNoticeLabel.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 12),
            readOnlyNoticeLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: bar.trailingAnchor, constant: -12),
        ])
        bar.isHidden = true
        return bar
    }()

    /// The user tried to enter Edit on a save-refused document; the notice explains
    /// why until the refusal clears (revert/reload into a writable encoding).
    private var saveRefusalNoticeRequested = false

    /// `capabilities.editing` the web layer last received in a full render.
    /// `applyDocumentText` reuses the last request's capabilities, so a change (revert
    /// into or out of a refused encoding) must go out as a full render.
    private var webEditingCapability: Bool?

    // MARK: - Init

    init() {
        // Initial view: reading, on the user's configured default surface.
        self.viewState = ViewState(
            interaction: .reading,
            surface: SettingsStore.shared.load().defaultReadingSurface)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 860, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)

        super.init(window: window)
        shouldCascadeWindows = true
        window.delegate = self
        buildContentUI(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DocumentWindowController is programmatic-only")
    }

    /// `NSDocument.addWindowController` sets `document` AFTER init — the render
    /// pipeline (asset scope, initial render) needs the document, so it starts here.
    override var document: AnyObject? {
        didSet {
            guard markdownDocument != nil, host == nil else { return }
            observeUndoBoundaries()
            startWebHost()
            applyViewState(pushModeToWeb: false)
        }
    }

    deinit {
        for observer in undoBoundaryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - UI construction

    private func buildContentUI(in window: NSWindow) {
        let root = AppearanceObservingRootView()
        root.onAppearanceChange = { [weak self] in self?.appearanceDidChange() }
        window.contentView = root

        interactionControl = NSSegmentedControl(
            labels: ["Reading", "Edit"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(interactionSegmentChanged(_:)))
        surfaceControl = NSSegmentedControl(
            labels: ["Rendered", "Source"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(surfaceSegmentChanged(_:)))

        // A11y (M3): VoiceOver names for the two unlabeled segmented controls (the
        // segment titles alone don't say what the GROUP switches) + stable
        // identifiers for UI automation.
        interactionControl.setAccessibilityLabel("Reading or editing mode")
        interactionControl.setAccessibilityIdentifier("mdpreview.chrome.interaction")
        surfaceControl.setAccessibilityLabel("Rendered or source view")
        surfaceControl.setAccessibilityIdentifier("mdpreview.chrome.surface")

        chromeBar.orientation = .horizontal
        chromeBar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        chromeBar.translatesAutoresizingMaskIntoConstraints = false
        chromeBar.addView(interactionControl, in: .leading)
        chromeBar.addView(surfaceControl, in: .trailing)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false

        // Notice bar over the content area; a hidden bar takes no space (stack view).
        let contentStack = NSStackView(views: [readOnlyNoticeBar, contentContainer])
        contentStack.orientation = .vertical
        contentStack.alignment = .width
        contentStack.distribution = .fill
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentContainer.setContentHuggingPriority(.defaultLow, for: .vertical)
        contentContainer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        root.addSubview(chromeBar)
        root.addSubview(separator)
        root.addSubview(contentStack)

        NSLayoutConstraint.activate([
            chromeBar.topAnchor.constraint(equalTo: root.topAnchor),
            chromeBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            chromeBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            separator.topAnchor.constraint(equalTo: chromeBar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            contentStack.topAnchor.constraint(equalTo: separator.bottomAnchor),
            contentStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            readOnlyNoticeBar.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
            contentContainer.widthAnchor.constraint(equalTo: contentStack.widthAnchor),
        ])

        syncChromeToViewState()
    }

    private func startWebHost() {
        guard let doc = markdownDocument else { return }
        guard let webDir = BundleLocator.resolved().webDirectoryURL,
              BundleLocator.resolved().hasWebBundle else {
            NSLog("[mdpreview] document window: web bundle missing; only the source editor will work")
            return
        }
        // Asset scope: the document's directory (or vault root) — exactly the appex
        // policy. An untitled document has no directory yet, so it gets a never-created
        // temp scope: every asset read is rejected until the file is saved and the
        // window is reopened (re-scoping on Save As is deferred to M2a).
        let scopeURL = doc.fileURL ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-untitled-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("Untitled.md", isDirectory: false)
        let resolver = AssetResolver(documentURL: scopeURL, renderToken: sessionRenderToken)
        // N2: the document window opts INTO first-paint-flash suppression (webview
        // starts hidden + transparent; didRenderHeight reveals it). App-only — the
        // appex/settings callers keep the default (M10: QL behavior unchanged).
        let host = WebPreviewHost(
            webDirectoryURL: webDir, assetResolver: resolver, suppressesFirstPaintFlash: true)
        host.delegate = self
        self.assetResolver = resolver
        self.host = host
        host.load()
    }

    // MARK: - Chrome actions

    @objc private func interactionSegmentChanged(_ sender: NSSegmentedControl) {
        requestInteraction(sender.selectedSegment == 1 ? .editing : .reading)
    }

    @objc private func surfaceSegmentChanged(_ sender: NSSegmentedControl) {
        viewState.surface = sender.selectedSegment == 1 ? .source : .rendered
        applyViewState(pushModeToWeb: true)
    }

    private func syncChromeToViewState() {
        interactionControl.selectedSegment = viewState.interaction == .editing ? 1 : 0
        surfaceControl.selectedSegment = viewState.surface == .source ? 1 : 0
    }

    // MARK: - View menu actions (N1 — responder-chain targets for ⇧⌘E / ⌘1 / ⌘2)

    @objc func toggleEditingMode(_ sender: Any?) {
        requestInteraction(viewState.interaction == .editing ? .reading : .editing)
    }

    // MARK: - Save-refused write gate

    /// Every save of this document is refused for its encoding; both editing
    /// surfaces are read-only (see `DocumentViewPolicy.editingAllowed`).
    private var saveRefused: Bool {
        markdownDocument?.isSaveRefusedForEncoding == true
    }

    /// Single funnel for user requests to change the interaction (Edit segment,
    /// View > Edit). A save-refused document stays in Reading (the segment snaps
    /// back) and the notice explains why.
    private func requestInteraction(_ interaction: Interaction) {
        let requested = ViewState(interaction: interaction, surface: viewState.surface)
        let admitted = DocumentViewPolicy.admittedView(requested, saveRefused: saveRefused)
        if admitted != requested { saveRefusalNoticeRequested = true }
        viewState = admitted
        applyViewState(pushModeToWeb: true)
    }

    /// Re-evaluates the write gate after the buffer was replaced from disk (revert /
    /// reload can change the encoding): drops a stale notice request, refreshes the
    /// Edit segment's explanation, and coerces the view out of editing when the
    /// document became save-refused. Returns whether `viewState` changed.
    private func reevaluateSaveRefusal() -> Bool {
        let refused = saveRefused
        if !refused { saveRefusalNoticeRequested = false }
        let admitted = DocumentViewPolicy.admittedView(viewState, saveRefused: refused)
        guard admitted != viewState else { return false }
        saveRefusalNoticeRequested = true
        viewState = admitted
        return true
    }

    /// Shows, updates or hides the read-only notice bar for the INSTALLED content
    /// host, and keeps the Edit segment's tooltip explanation in step.
    private func updateReadOnlyNotice() {
        let refused = saveRefused
        let explanation = refused ? (markdownDocument?.saveRefusalExplanation ?? "") : ""
        interactionControl.setToolTip(refused ? explanation : nil, forSegment: 1)
        let host = currentContentHost ?? .webView
        let notice = DocumentViewPolicy.readOnlyNotice(
            contentHost: host,
            byteCount: host == .sourceEditor ? (markdownDocument?.markdownText.utf8.count ?? 0) : 0,
            saveRefused: refused,
            saveRefusalExplanation: explanation,
            editAttempted: saveRefusalNoticeRequested)
        readOnlyNoticeLabel.stringValue = notice ?? ""
        readOnlyNoticeBar.isHidden = notice == nil
    }

    /// Applies both read-only causes to the raw editor (byte cap, save refused).
    private func updateEditorEditability() {
        editorTextView?.isEditable = DocumentViewPolicy.rawEditorIsEditable(
            byteCount: markdownDocument?.markdownText.utf8.count ?? 0,
            saveRefused: saveRefused)
    }

    @objc func showRenderedSurface(_ sender: Any?) {
        guard viewState.surface != .rendered else { return }  // already there: no echo render
        viewState.surface = .rendered
        applyViewState(pushModeToWeb: true)
    }

    @objc func showSourceSurface(_ sender: Any?) {
        guard viewState.surface != .source else { return }
        viewState.surface = .source
        applyViewState(pushModeToWeb: true)
    }

    // MARK: - Web-edit busy state (P0.7 — tracker + bounded escape-hatch timer)

    /// Single funnel for every busy-tracker event: applies the pure transition, then
    /// (re)arms the bounded timer while busy / disarms it when clear. The timer is
    /// restarted on each bridge event. Typing in a textarea emits no such events,
    /// so an expired timer cannot establish that the web editor has settled.
    private func applyWebEditBusyEvent(_ event: WebEditBusyTracker.Event) {
        webEditBusy.apply(event)
        webEditBusyTimer?.invalidate()
        webEditBusyTimer = nil
        guard webEditBusy.isBusy else { return }
        webEditBusyTimer = Timer.scheduledTimer(
            withTimeInterval: Self.webEditBusyTimeout, repeats: false
        ) { [weak self] _ in
            self?.applyWebEditBusyEvent(.timeout)
        }
    }

    // MARK: - Surface routing

    /// Applies `viewState`: swaps the hosting view per the locked policy map and,
    /// when a web surface shows, pushes any pending buffer text + the mode. Pass
    /// `pushModeToWeb: false` when the STATE CHANGE CAME FROM THE WEB (modeChanged)
    /// to avoid an echo `setMode`.
    private func applyViewState(pushModeToWeb: Bool) {
        syncChromeToViewState()
        let target = DocumentViewPolicy.contentHost(for: viewState)

        // Any surface change is a typing-coalescing boundary.
        closeTypingUndoGroup()

        switch target {
        case .webView:
            if currentContentHost != .webView {
                installContent(hostWebViewOrPlaceholder())
                currentContentHost = .webView
            }
            if webDocumentDirty {
                // The flush CARRIES the target view (applyDocumentText re-renders
                // with it), so a separate setMode here would be a redundant
                // second transition racing the flush — skip it.
                pushDocumentToWeb()
            } else if pushModeToWeb, hostReady {
                host?.setMode(viewState)
            }
        case .sourceEditor:
            // P0.3: leaving rendered editing or a busy web content host must
            // settle-and-wait before the webview detaches — a fire-and-forget nudge
            // can lose the race with detach and drop the user's edit.
            // The whole branch body is deferred into the settle completion (bounded
            // by detachSettleTimeout so a dead bridge can't wedge the UI).
            let needsSettle = appliedViewState.map {
                DocumentViewPolicy.needsSettleBeforeDetach(
                    view: $0, webEditBusy: webEditBusy.isBusy)
            } ?? false
            if needsSettle, currentContentHost == .webView, let host {
                beginSettledDetach(host: host)
            } else {
                installSourceEditorSurface()
            }
        }
        appliedViewState = viewState
        updateReadOnlyNotice()
    }

    /// P0.3: keeps the webview attached until `settleEdits` resolves — and, when the
    /// outcome reports a NON-TERMINAL commit (`.posted`/`.pending`),
    /// further until that editId's terminal verdict lands in
    /// `didApplyEdit` (or the bounded fallback fires) — THEN installs the native
    /// editor. The generation token makes all three continuations (settle, verdict,
    /// timer) mutually exclusive; every path re-checks the CURRENT viewState inside
    /// installSourceEditorSurface (the user may have switched again while waiting).
    private func beginSettledDetach(host: WebPreviewHost) {
        detachSettleGeneration += 1
        let generation = detachSettleGeneration
        detachAwaitedEditId = nil
        armDetachSettleTimer(generation: generation)
        host.settleEdits { [weak self] outcome in
            guard let self, self.detachSettleGeneration == generation else { return }
            // Settle outcomes are webEditBusy clear edges (idle/cancelled/
            // unavailable — no render will come; posted/pending keep gating on the
            // in-flight editId until its apply render lands).
            self.applyWebEditBusyEvent(.settleResolved(outcome))
            let decision = DocumentViewPolicy.settledDetachDecision(for: outcome) { editId in
                // Recent-terminal ring: the verdict may have RACED AHEAD of this
                // settle resolution — parking on it then would only ever time out.
                self.markdownDocument?.editReachedTerminalStateRecently(editId) == true
            }
            switch decision {
            case .installNow:
                self.finishSettledDetach(generation: generation)
            case .awaitEdit(let editId):
                // P0.8 caller contract: the commit's verdict has NOT
                // been handed down — detaching the webview now could lose the race
                // and drop the just-committed text. Keep the webview attached; the
                // didApplyEdit verdict path (ANY verdict is terminal) resolves this
                // waiter. Re-arm for a FRESH bounded window (the settle round-trip
                // already consumed part of the first).
                self.detachAwaitedEditId = editId
                self.armDetachSettleTimer(generation: generation)
            }
        }
    }

    /// (Re)arms the bounded settled-detach fallback for `generation`. On timeout the
    /// editor installs ANYWAY — deliberate ASYMMETRY vs the N3 save waiter (which
    /// FAILS on timeout): a save that proceeds writes pre-edit bytes to disk, but a
    /// detach has no bytes at stake — the verdict, whenever it lands, mutates the
    /// buffer regardless of which native view is installed, and the web ghost's own
    /// bounded restore reconverges the web side. Wedging the surface swap on a dead
    /// bridge would be strictly worse; log and move on.
    private func armDetachSettleTimer(generation: Int) {
        detachSettleTimer?.invalidate()
        detachSettleTimer = Timer.scheduledTimer(
            withTimeInterval: Self.detachSettleTimeout, repeats: false
        ) { [weak self] _ in
            guard let self, self.detachSettleGeneration == generation else { return }
            if let editId = self.detachAwaitedEditId {
                NSLog("[mdpreview] settled detach: no terminal verdict for %@ within %.1fs; detaching anyway",
                      editId, Self.detachSettleTimeout)
            }
            self.finishSettledDetach(generation: generation)
        }
    }

    /// Single continuation funnel for a settled detach: consumes `generation` (any
    /// late settle completion / verdict / timer becomes a no-op), drops the waiter
    /// state, and installs the editor (which re-checks the CURRENT viewState).
    private func finishSettledDetach(generation: Int) {
        guard detachSettleGeneration == generation else { return }
        detachSettleGeneration += 1
        detachSettleTimer?.invalidate()
        detachSettleTimer = nil
        detachAwaitedEditId = nil
        installSourceEditorSurface()
    }

    /// The (formerly inline) .sourceEditor branch body. Runs synchronously on the
    /// idle path and as the deferred continuation of a settled detach — hence the
    /// re-check: viewState may have moved off the editor while settling.
    private func installSourceEditorSurface() {
        guard DocumentViewPolicy.contentHost(for: viewState) == .sourceEditor else { return }
        // P0.5: consume the deferred-refresh flag. refreshEditorFromBuffer keeps its
        // own string-compare guard, so a flag set spuriously (or divergence with no
        // flag — e.g. undo while web-visible) both resolve to exactly one cheap
        // compare + at most one rebuild, at surface-switch time instead of per commit.
        editorNeedsRefresh = false
        refreshEditorFromBuffer()
        // Raw-editor guards: past the byte cap, or for a save-refused document, the
        // editor is read-only + noticed. (Pending editor text was flushed by
        // closeTypingUndoGroup in applyViewState, so the buffer byte count is current.)
        updateEditorEditability()
        if currentContentHost != .sourceEditor {
            installContent(editorScrollView)
            currentContentHost = .sourceEditor
        }
        updateReadOnlyNotice()
        if let textView = editorTextView { window?.makeFirstResponder(textView) }
    }

    private func hostWebViewOrPlaceholder() -> NSView {
        host?.webView ?? NSView()
    }

    private func installContent(_ view: NSView) {
        contentContainer.subviews.forEach { $0.removeFromSuperview() }
        view.frame = contentContainer.bounds
        view.autoresizingMask = [.width, .height]
        contentContainer.addSubview(view)
    }

    /// Editor text mirrors the buffer. Programmatic replacement only when they
    /// diverge (web block edit, revert) — a plain `string` set does not register
    /// undo, so it must never run for editor-originated changes (they're already
    /// identical by write-through).
    private func refreshEditorFromBuffer() {
        guard let doc = markdownDocument, let textView = editorTextView else { return }
        if !textView.string.utf8.elementsEqual(doc.markdownText.utf8) {
            textView.string = doc.markdownText
        }
    }

    // MARK: - Rendering

    /// Returns the render generation stamped on the issued push, or
    /// nil when no push was issued — callers reporting a reconverge push to the busy
    /// tracker must key it to the ACTUAL serial, never a guessed one.
    @discardableResult
    private func pushDocumentToWeb() -> Int? {
        guard hostReady, let host, let doc = markdownDocument else { return nil }
        // applyDocumentText keeps the last request's capabilities: a changed editing
        // grant (revert into or out of a save-refused encoding) needs a full render.
        if webEditingCapability != DocumentViewPolicy.editingAllowed(saveRefused: saveRefused) {
            return renderFullDocument()
        }
        // Revision must be current BEFORE it crosses the bridge (debounce contract).
        flushPendingEditorText()
        issuedRenderGeneration += 1
        host.applyDocumentText(
            markdown: doc.markdownText,
            documentRevision: doc.documentRevision,
            view: viewState)
        webDocumentDirty = false
        return issuedRenderGeneration
    }

    @discardableResult
    private func renderFullDocument() -> Int? {
        guard hostReady, let host, let doc = markdownDocument else { return nil }
        flushPendingEditorText()
        let appearance = resolveAppearance()
        let editingEnabled = DocumentViewPolicy.editingAllowed(saveRefused: saveRefused)
        let request = RenderRequestFactory.documentRequest(
            markdown: doc.markdownText,
            settings: SettingsStore.shared.load(),
            view: DocumentViewPolicy.admittedView(viewState, saveRefused: saveRefused),
            documentRevision: doc.documentRevision,
            appearance: appearance,
            editingEnabled: editingEnabled,
            renderToken: sessionRenderToken)
        issuedRenderGeneration += 1
        host.render(request)
        webEditingCapability = editingEnabled
        webDocumentDirty = false
        return issuedRenderGeneration
    }

    private func resolveAppearance() -> Appearance {
        guard let contentView = window?.contentView else { return .light }
        return AppearanceResolver.resolve(from: contentView.effectiveAppearance)
    }

    private func appearanceDidChange() {
        guard hostReady else { return }
        host?.setAppearance(resolveAppearance())
    }

    // MARK: - Document lifecycle hooks (called by MarkdownDocument)

    /// The buffer was replaced OUTSIDE the editor write-through path — undo/redo of a
    /// block edit, or an external-change revert. Refresh both surfaces.
    func documentBufferDidChangeExternally() {
        // The replaced buffer is authoritative: any debounced editor text is now
        // obsolete and must be DISCARDED, never flushed over the new buffer (a
        // revert would otherwise be silently undone by stale editor text).
        pendingEditorSync = false
        closeTypingUndoGroup()
        refreshEditorFromBuffer()
        // A revert can change the encoding (and with it the write gate) or the size.
        updateEditorEditability()
        if reevaluateSaveRefusal() {
            // Became save-refused while editing: leave editing. applyViewState
            // flushes the replaced buffer to the (now visible) web surface.
            webDocumentDirty = true
            applyViewState(pushModeToWeb: true)
            return
        }
        if DocumentViewPolicy.contentHost(for: viewState) == .webView {
            pushDocumentToWeb()
        } else {
            webDocumentDirty = true
        }
        updateReadOnlyNotice()
    }

    // MARK: - Typing undo groups (groupsByEvent = false)

    /// Belt-and-suspenders for the P1 desync: close the typing group at every
    /// undo/redo boundary of the DOCUMENT's manager, so the mirror flag can never
    /// straddle a pass in which the manager closes our group itself. Fires BEFORE
    /// the pass replays, which also flushes debounced editor text first (the undo
    /// replay must land on a current buffer).
    private func observeUndoBoundaries() {
        guard undoBoundaryObservers.isEmpty,
              let undoManager = markdownDocument?.undoManager else { return }
        let names: [Notification.Name] = [
            .NSUndoManagerWillUndoChange,
            .NSUndoManagerWillRedoChange,
        ]
        undoBoundaryObservers = names.map { name in
            NotificationCenter.default.addObserver(
                forName: name, object: undoManager, queue: .main
            ) { [weak self] _ in
                self?.closeTypingUndoGroup()
            }
        }
    }

    private func openTypingUndoGroupIfNeeded() {
        guard let undoManager = markdownDocument?.undoManager else { return }
        guard !undoManager.isUndoing, !undoManager.isRedoing else { return }
        // Heal first: `undo()` at grouping level 1 closes the open group
        // ITSELF — a stale `true` here would skip beginUndoGrouping and let a later
        // close call endUndoGrouping unbalanced (NSInternalInconsistency crash).
        typingUndoGroupOpen = TypingUndoCoalescing.healedOpenFlag(
            flagOpen: typingUndoGroupOpen,
            groupingLevel: undoManager.groupingLevel)
        if !typingUndoGroupOpen {
            undoManager.beginUndoGrouping()
            typingUndoGroupOpen = true
        }
        restartTypingIdleTimer()
    }

    private func closeTypingUndoGroup() {
        typingIdleTimer?.invalidate()
        typingIdleTimer = nil
        // Every coalescing boundary is also a buffer-sync boundary.
        flushPendingEditorText()
        guard typingUndoGroupOpen else { return }
        typingUndoGroupOpen = false
        // The next keystroke must START a registration, never amend one from the
        // closed group.
        editorTextView?.breakUndoCoalescing()
        guard let undoManager = markdownDocument?.undoManager else { return }
        if TypingUndoCoalescing.shouldEndGroup(
            groupingLevel: undoManager.groupingLevel,
            isUndoing: undoManager.isUndoing,
            isRedoing: undoManager.isRedoing) {
            undoManager.endUndoGrouping()
        }
    }

    /// Reconciles the DEBOUNCED editor text into the canonical buffer (full
    /// MarkdownTextBuffer rebuild + revision bump — see syncEditorText). Runs at:
    /// every typing-coalescing boundary (pause/focus loss/surface switch/undo-redo
    /// boundary/window close), before any applyDocumentText push or full render,
    /// before editApplied validation, and — via the save-boundary group close
    /// (`closeTypingUndoGroupAtSaveBoundary`, save-boundary rule) — from
    /// MarkdownDocument.data(ofType:) for save/autosave. No-op when nothing is
    /// pending.
    func flushPendingEditorText() {
        guard pendingEditorSync else { return }
        pendingEditorSync = false
        guard let doc = markdownDocument, let textView = editorTextView else { return }
        doc.syncEditorText(textView.string)
    }

    private func restartTypingIdleTimer() {
        typingIdleTimer?.invalidate()
        typingIdleTimer = Timer.scheduledTimer(
            withTimeInterval: Self.typingIdleInterval,
            repeats: false
        ) { [weak self] _ in
            self?.closeTypingUndoGroup()
        }
    }

    // MARK: - Export (File > Export, routed through the responder chain — M2b)

    @objc func exportDocumentAsHTML(_ sender: Any?) { runExport(.html) }
    @objc func exportDocumentAsPDF(_ sender: Any?) { runExport(.pdf) }
    @objc func exportDocumentAsDocx(_ sender: Any?) { runExport(.docx) }
    @objc func exportDocumentAsOdt(_ sender: Any?) { runExport(.odt) }

    private func runExport(_ format: ExportFormat) {
        guard let window, let doc = markdownDocument else { NSSound.beep(); return }
        // The export must see the CURRENT buffer: reconcile any debounced editor
        // text (and close the typing group — an export is a coalescing boundary).
        closeTypingUndoGroup()
        if format.requiresWebView, !hostReady {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(format.displayName) export is not ready"
            alert.informativeText = "The rendered preview is still loading. Try again in a moment."
            alert.addButton(withTitle: "OK")
            alert.beginSheetModal(for: window)
            return
        }
        exportCoordinator.export(format, context: .init(
            window: window,
            document: doc,
            host: host,
            webDirectoryURL: BundleLocator.resolved().webDirectoryURL,
            renderToken: sessionRenderToken,
            prepareWebCapture: { [weak self] completion in
                guard let self else { completion(ExportCaptureError.notReady); return }
                self.prepareWebCaptureForExport(completion: completion)
            },
            finishWebCapture: { [weak self] in
                self?.finishWebCaptureForExport()
            }))
    }

    // MARK: - Export web-capture orchestration
    //
    // State machine (per web-capture export, after the save panel is confirmed):
    //
    //   idle ──prepare──▶ (flush editor text; compute ExportCapturePlan)
    //     │ plan.needsEditorReattach: attach the webview over the source editor
    //     │ plan.needsExportRender:   push {user interaction, rendered} + light
    //     │                           appearance + "default" Mermaid, ARM the
    //     │                           rendered-handshake waiter (with timeout),
    //     │                           then wait ──rendered──▶ capture
    //     │ otherwise:                capture immediately (fast path)
    //   capture ──complete/fail──▶ finish:
    //     │ plan.needsRestoreRender:  re-render the user's exact ViewState with the
    //     │                           live appearance (undoes the export render)
    //     │ plan.needsEditorReattach: reinstall the source editor + focus
    //   ──▶ idle
    //
    // `viewState` is NEVER mutated by the export — it IS the restore target.

    enum ExportCaptureError: LocalizedError {
        case notReady
        case renderFailed(String)
        case timedOut

        var errorDescription: String? {
            switch self {
            case .notReady:
                return "The rendered preview is not ready. Try again in a moment."
            case .renderFailed(let message):
                return "The document could not be re-rendered for export: \(message)"
            case .timedOut:
                return "Timed out waiting for the document to render for export."
            }
        }
    }

    /// Ceiling on the export-render handshake wait (Mermaid/KaTeX-heavy documents
    /// re-render well inside this; a hung web layer must not wedge the export UI).
    private static let exportRenderTimeout: TimeInterval = 15

    /// Non-nil while an export owns the web surface; consumed by the restore.
    private var exportCapturePlan: DocumentViewPolicy.ExportCapturePlan?
    /// Armed BEFORE the export render is issued; resolved by the next rendered
    /// handshake (or a render failure / the timeout).
    private var exportRenderWaiter: ((Error?) -> Void)?
    private var exportRenderTimeoutTimer: Timer?

    /// Coordinator hook (post-panel, pre-capture): brings the webview into the
    /// exact state the capture needs — current buffer, attached + rendered
    /// surface, light appearance, default Mermaid theme — and calls back once the
    /// rendered handshake confirms it (fixes 1+2).
    private func prepareWebCaptureForExport(completion: @escaping (Error?) -> Void) {
        guard hostReady, let host, let doc = markdownDocument else {
            completion(ExportCaptureError.notReady)
            return
        }
        // Belt-and-suspenders flush: runExport already closed the typing group, but
        // preparation runs after the async save panel — reconcile again.
        closeTypingUndoGroup()

        let appearance = resolveAppearance()
        let plan = DocumentViewPolicy.exportCapturePlan(
            userView: viewState,
            appearance: appearance,
            // The live render's Mermaid theme is derived from the appearance
            // (RenderRequestFactory.documentRequest) — mirror that derivation here.
            mermaidTheme: appearance == .dark ? "dark" : "default",
            webDocumentDirty: webDocumentDirty)
        exportCapturePlan = plan

        if plan.needsEditorReattach {
            // The source editor was showing: a detached webview has no live layout
            // surface (PDF prints blank). Attach it WITHOUT touching `viewState`.
            installContent(hostWebViewOrPlaceholder())
            currentContentHost = .webView
        }

        guard plan.needsExportRender else {
            completion(nil)   // fast path: the live surface is already capture-ready
            return
        }

        // Arm the waiter BEFORE issuing the render so the handshake can't be missed.
        exportRenderWaiter = completion
        exportRenderTimeoutTimer = Timer.scheduledTimer(
            withTimeInterval: Self.exportRenderTimeout, repeats: false
        ) { [weak self] _ in
            self?.resolveExportRenderWait(with: ExportCaptureError.timedOut)
        }

        // The temporary export render: user's interaction on the RENDERED surface,
        // LIGHT appearance (the factory derives mermaidTheme "default" from it).
        let editingEnabled = DocumentViewPolicy.editingAllowed(saveRefused: saveRefused)
        let request = RenderRequestFactory.documentRequest(
            markdown: doc.markdownText,
            settings: SettingsStore.shared.load(),
            view: DocumentViewPolicy.admittedView(plan.exportView, saveRefused: saveRefused),
            documentRevision: doc.documentRevision,
            appearance: .light,
            editingEnabled: editingEnabled,
            renderToken: sessionRenderToken)
        issuedRenderGeneration += 1  // every native-issued render carries a serial
        host.render(request)
        webEditingCapability = editingEnabled
        webDocumentDirty = false
    }

    /// Coordinator hook (every terminal path): restores the user's exact prior
    /// state — their ViewState re-rendered with the live appearance, and the source
    /// editor (with focus) when it was showing.
    private func finishWebCaptureForExport() {
        exportRenderTimeoutTimer?.invalidate()
        exportRenderTimeoutTimer = nil
        exportRenderWaiter = nil
        guard let plan = exportCapturePlan else { return }
        exportCapturePlan = nil
        if plan.needsRestoreRender {
            // `viewState` was never mutated: this re-renders the user's exact view
            // with the window's live appearance + derived Mermaid theme.
            renderFullDocument()
        }
        if plan.needsEditorReattach {
            // Reinstalls the editor surface and returns keyboard focus to it.
            applyViewState(pushModeToWeb: false)
        }
    }

    private func resolveExportRenderWait(with error: Error?) {
        exportRenderTimeoutTimer?.invalidate()
        exportRenderTimeoutTimer = nil
        guard let waiter = exportRenderWaiter else { return }
        exportRenderWaiter = nil
        waiter(error)
    }
}

// MARK: - NSTextViewDelegate (raw-source editor)

extension DocumentWindowController: NSTextViewDelegate {

    /// One shared undo stack: the editor registers its typing on the DOCUMENT's manager.
    func undoManager(for view: NSTextView) -> UndoManager? {
        markdownDocument?.undoManager
    }

    func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        // The registration this change triggers must land inside an open group
        // (groupsByEvent is off). Undo/redo replays register on the opposite stack
        // inside the manager's own group — never open ours there.
        openTypingUndoGroupIfNeeded()
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard let doc = markdownDocument, let textView = editorTextView else { return }
        if DocumentViewPolicy.contentHost(for: viewState) == .webView {
            // Only undo/redo of typing can change the text while a web surface is
            // visible — sync + refresh immediately (not a per-keystroke path).
            doc.syncEditorText(textView.string)
            pushDocumentToWeb()
        } else {
            // Per-keystroke path: mark pending only — the full buffer
            // rebuild (and its revision bump) is debounced to the same coalescing
            // boundaries as the undo-group close; every consumer (save, render,
            // push, editApplied validation) flushes before reading the buffer.
            pendingEditorSync = true
            webDocumentDirty = true
            restartTypingIdleTimer()
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        closeTypingUndoGroup()
    }
}

// MARK: - TypingUndoGroupOwner (save boundary)

extension DocumentWindowController: TypingUndoGroupOwner {

    /// Save-boundary hook invoked by `MarkdownDocument.data(ofType:)`: a save
    /// mid-typing-burst closes the burst's undo group — which flushes the
    /// debounced editor text FIRST — BEFORE the document reads its buffer, so the
    /// saved bytes carry the burst and the later typing-idle close is a no-op
    /// that can never re-dirty the just-saved document.
    func closeTypingUndoGroupAtSaveBoundary() {
        closeTypingUndoGroup()
    }
}

// MARK: - NSWindowDelegate

extension DocumentWindowController: NSWindowDelegate {

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        // P0.7 (M4): while a web block edit is open / a commit is applying, the
        // DOCUMENT's manager must not serve ⌘Z (an undo replay would splice the
        // buffer under the in-flight cycle). Returning nil is safe both ways: with
        // the WKWebView first responder, WebKit supplies its OWN manager for the
        // textarea's typing; otherwise the Edit menu item simply disables.
        webEditBusy.isBusy ? nil : markdownDocument?.undoManager
    }

    func windowWillClose(_ notification: Notification) {
        closeTypingUndoGroup()
        // Scheduled timers retain their closures' captures until fired; the window is
        // going away — drop the busy/detach escape hatches now.
        webEditBusyTimer?.invalidate()
        webEditBusyTimer = nil
        detachSettleTimer?.invalidate()
        detachSettleTimer = nil
        detachAwaitedEditId = nil
    }
}

// MARK: - WebEditSettling (settle-before-save seam — N3)

extension DocumentWindowController: WebEditSettling {

    /// MarkdownDocument's save override funnels through here so the settle outcome
    /// ALSO feeds the busy tracker (idle/cancelled/unavailable are clear edges;
    /// posted/pending re-key the busy window to the in-flight editId). A missing/
    /// not-ready host is `.settled(.unavailable)`: the save proceeds on
    /// buffer-canonical bytes — with no web layer there is nothing in flight to lose.
    /// A failed call to the live editor is `.callFailed` (the command fails); the
    /// busy tracker still sees it as a clear edge, as before.
    func settleWebEdits(_ completion: @escaping (SettleEditsCallResult) -> Void) {
        guard hostReady, let host else {
            completion(.settled(.unavailable))
            return
        }
        host.settleEditsReportingCallFailure { [weak self] result in
            switch result {
            case .settled(let outcome):
                self?.applyWebEditBusyEvent(.settleResolved(outcome))
            case .callFailed:
                self?.applyWebEditBusyEvent(.settleResolved(.unavailable))
            }
            completion(result)
        }
    }
}

// MARK: - NSMenuItemValidation (N1 — state-aware View + Export items)

extension DocumentWindowController: NSMenuItemValidation {

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleEditingMode(_:)):
            menuItem.state = viewState.interaction == .editing ? .on : .off
            return markdownDocument != nil
        case #selector(showRenderedSurface(_:)):
            menuItem.state = viewState.surface == .rendered ? .on : .off
            return markdownDocument != nil
        case #selector(showSourceSurface(_:)):
            menuItem.state = viewState.surface == .source ? .on : .off
            return markdownDocument != nil
        case #selector(exportDocumentAsHTML(_:)),
             #selector(exportDocumentAsPDF(_:)),
             #selector(exportDocumentAsDocx(_:)),
             #selector(exportDocumentAsOdt(_:)):
            // N1: the export items used to beep with no document — enabled only when
            // this controller actually has a document + window to run the panel on.
            return markdownDocument != nil && window != nil
        default:
            return true
        }
    }
}

// MARK: - Menu command dispatch (SwiftUI menu buttons → responder chain)

/// SwiftUI `.commands` buttons are not NSMenuItem-validated: they stay enabled and
/// their key equivalents always fire. Dispatch therefore validates on invocation:
/// resolve the responder-chain target (key window → its window controller → its
/// NSDocument → … → NSApp / NSDocumentController), ask THAT target exactly what
/// AppKit would ask for an AppKit-built item (`validateMenuItem` /
/// `validateUserInterfaceItem`), and only then send. A disabled or missing target is
/// reported to the caller (which beeps — the standard "nothing to act on" cue), e.g.
/// ⌘S with only the settings window open, or Revert To Saved on an unedited document.
@MainActor
enum DocumentMenuCommand {

    /// File-menu document commands, in menu order. `autosavesInPlace` documents use
    /// Duplicate (not Save As) on ⇧⌘S. `saveDocument:` reaches
    /// `MarkdownDocument.save(to:ofType:for:completionHandler:)` with `.saveOperation`
    /// (or `.saveAsOperation` for a never-saved document), i.e. the settle-before-save
    /// path. `duplicateDocument:` writes via `duplicateAndReturnError` instead, so
    /// `MarkdownDocument.duplicate(_:)` settles an open web block edit before it.
    static let save = #selector(NSDocument.save(_:))
    static let duplicate = #selector(NSDocument.duplicate(_:))
    static let revertToSaved = #selector(NSDocument.revertToSaved(_:))

    /// Whether `target` handles `action` and currently enables it.
    static func isEnabled(_ action: Selector, on target: AnyObject) -> Bool {
        guard target.responds(to: action) else { return false }
        let probe = NSMenuItem(title: "", action: action, keyEquivalent: "")
        if let validator = target as? NSMenuItemValidation {
            return validator.validateMenuItem(probe)
        }
        if let validator = target as? NSUserInterfaceValidations {
            return validator.validateUserInterfaceItem(probe)
        }
        return true
    }

    /// Sends `action` down the responder chain iff its target exists and validates.
    /// Returns false when nothing was sent (no target, disabled, or unhandled).
    @discardableResult
    static func send(_ action: Selector) -> Bool {
        let application = NSApplication.shared
        guard let target = application.target(forAction: action, to: nil, from: nil) as AnyObject?,
              isEnabled(action, on: target) else { return false }
        return application.sendAction(action, to: target, from: nil)
    }
}

// MARK: - WebPreviewHostDelegate (app document window — NSWorkspace allowed HERE)

extension DocumentWindowController: WebPreviewHostDelegate {

    func webPreviewHostDidBecomeReady(_ host: WebPreviewHost, schemaVersion: Int) {
        guard host === self.host else { return }
        if schemaVersion != BridgeContract.schemaVersion {
            // Bundle drift: the render below will fail the viewer's validation and
            // plaintext-fallback (its graceful path); surface the drift loudly here.
            NSLog("[mdpreview] document window: bridge schema mismatch (web %d, native %d)",
                  schemaVersion, BridgeContract.schemaVersion)
        }
        hostReady = true
        renderFullDocument()
        if DocumentViewPolicy.contentHost(for: viewState) == .webView, currentContentHost != .webView {
            applyViewState(pushModeToWeb: false)
        }
    }

    func webPreviewHost(_ host: WebPreviewHost, didRenderHeight height: Double) {
        // The document window is user-sized; render height is irrelevant here —
        // but the rendered message IS the export orchestration's handshake.
        guard host === self.host else { return }
        // N2: the first rendered handshake reveals the (init-hidden) webview — the
        // page now has real painted content, so no white flash can show.
        if host.webView.isHidden { host.webView.isHidden = false }
        // P0.7: handshakes consume issued pushes IN ORDER (FIFO
        // bridge), so this one completes the (completed+1)-th push. The tracker
        // clears busy ONLY at generation >= the tracked reconverge push's serial
        // with no mutable edit open — an unrelated render issued BEFORE the push
        // (export restore, appearance-driven, external push) carries a lower serial
        // and can never re-enable document undo mid-cycle.
        completedRenderGeneration += 1
        applyWebEditBusyEvent(.renderHandshake(generation: completedRenderGeneration))
        resolveExportRenderWait(with: nil)
    }

    func webPreviewHost(_ host: WebPreviewHost, didFailStage stage: String, message: String) {
        guard host === self.host else { return }
        NSLog("[mdpreview] document render error (%@): %@", stage, message)
        // N2: a failed FIRST render must not leave a permanently invisible surface —
        // the viewer's plaintext fallback (or its error text) is better than blank.
        if host.webView.isHidden { host.webView.isHidden = false }
        // P0.7 c: the render that would have cleared busy failed — clear now.
        applyWebEditBusyEvent(.stageFailed)
        // A failure while an export render is awaited fails the export loudly
        // (the coordinator restores the prior view state and alerts).
        resolveExportRenderWait(with: ExportCaptureError.renderFailed("\(stage): \(message)"))
    }

    func webPreviewHost(_ host: WebPreviewHost, didStartEditBlock start: Int, end: Int) {
        guard host === self.host else { return }
        // P0.7 SET edge: a mutable block edit opened — ⌘Z must route to the web
        // textarea (or disable), never replay document undo under the open edit.
        applyWebEditBusyEvent(.editBlockStarted)
    }

    func webPreviewHostDidCancelEditBlock(_ host: WebPreviewHost) {
        guard host === self.host else { return }
        // P0.7 CLEAR edge: Escape-cancel / clean blur triggers NO render — without
        // this, ⌘Z would stay dead until the bounded timer.
        applyWebEditBusyEvent(.editBlockCancelled)
    }

    func webPreviewHost(_ host: WebPreviewHost, didRequestOpen url: URL) {
        guard host === self.host else { return }
        // Delegate divergence (plan): the APP opens external links via NSWorkspace;
        // the appex uses extensionContext.open. The host already allowlisted the URL.
        NSWorkspace.shared.open(url)
    }

    func webPreviewHost(_ host: WebPreviewHost, didChangeMode view: ViewState) {
        guard host === self.host else { return }
        // webToolbar=false suppresses the web chrome, so this is defensive: keep the
        // native chrome in sync without echoing a setMode back. A save-refused
        // document never enters editing, even from the web side.
        let admitted = DocumentViewPolicy.admittedView(view, saveRefused: saveRefused)
        viewState = admitted
        applyViewState(pushModeToWeb: admitted != view)
    }

    func webPreviewHostDidRequestOpenInApp(_ host: WebPreviewHost) {
        // Already in the app — nothing to do (the affordance is appex-only).
    }

    func webPreviewHost(_ host: WebPreviewHost, didApplyEdit edit: WebPreviewHost.AppliedEdit) {
        guard host === self.host, let doc = markdownDocument else { return }
        // P0.7 SET edge: RECEIPT (before validation — every verdict path below
        // re-renders, so the busy window keys to this edit's apply push either way;
        // pendingWebCommitEditID clears on the push's rendered handshake).
        applyWebEditBusyEvent(.applyReceipt(editId: edit.editId))
        // Debounced editor text must be in the buffer BEFORE validation reads the
        // revision + line count (the staleness key must be current).
        flushPendingEditorText()
        // Gate order: correlation (session renderToken) → idempotency
        // (editId shape, replay) → staleness (revision) → bounds — all pre-mutation.
        let verdict = BlockEditValidator.validate(
            editId: edit.editId,
            renderToken: edit.renderToken,
            sessionRenderToken: sessionRenderToken,
            appliedEditIds: appliedEditIds,
            editRevision: edit.documentRevision,
            currentRevision: doc.documentRevision,
            startLine: edit.startLine,
            endLine: edit.endLine,
            lineCount: doc.buffer.lineCount)
        // Terminal verdict — set by the verdict switch. Its raw value is the
        // advisory outcome for the viewer's role="status" channel (sent AFTER the
        // switch; it races the apply push by design and never gates web state);
        // the document uses the verdict itself to gate explicit Save / Duplicate.
        let outcome: EditTerminalVerdict
        // The generation of the verdict's reconverge push (every path re-renders) —
        // reported to the busy tracker AFTER the switch.
        let reconvergeGeneration: Int?
        switch verdict {
        case .apply:
            closeTypingUndoGroup()  // the block edit is its own coarse undo step
            do {
                try doc.applyBlockEdit(
                    startLine: edit.startLine, endLine: edit.endLine, text: edit.text)
                appliedEditIds.record(edit.editId)
                outcome = .applied
                // P0.5 (M3): rebuild the NSTextView mirror ONLY when it is the live
                // surface; while hidden, defer to the .sourceEditor switch (a commit
                // per hidden rebuild was pure waste at scale).
                if DocumentViewPolicy.contentHost(for: viewState) == .sourceEditor {
                    refreshEditorFromBuffer()
                } else {
                    editorNeedsRefresh = true
                }
                reconvergeGeneration = pushDocumentToWeb()
            } catch {
                // The validator pre-screened bounds, so this is a race/defect — the
                // buffer is untouched (typed throw happens before mutation).
                NSLog("[mdpreview] block edit rejected by buffer (%@); re-rendering", "\(error)")
                outcome = .failed
                reconvergeGeneration = pushDocumentToWeb()
            }
        case .duplicateEditId:
            // Already reflected in the buffer — the re-render simply reconverges.
            NSLog("[mdpreview] block edit dropped (%@; edit rev %d, current %d, range %d..<%d of %d lines)",
                  "\(verdict)", edit.documentRevision, doc.documentRevision,
                  edit.startLine, edit.endLine, doc.buffer.lineCount)
            outcome = .duplicate
            webDocumentDirty = true
            reconvergeGeneration = pushDocumentToWeb()
        case .tokenMismatch, .malformedEditId, .staleRevision, .invalidRange:
            // Reject silently: log, drop the edit, re-render the CURRENT document so
            // the web view never displays the orphaned edit.
            NSLog("[mdpreview] block edit dropped (%@; edit rev %d, current %d, range %d..<%d of %d lines)",
                  "\(verdict)", edit.documentRevision, doc.documentRevision,
                  edit.startLine, edit.endLine, doc.buffer.lineCount)
            outcome = .rejected
            webDocumentDirty = true
            reconvergeGeneration = pushDocumentToWeb()
        }
        // Key the busy window to THIS verdict's reconverge push —
        // only its handshake (or a later one, which by FIFO proves it landed) may
        // clear pendingCommitEditId. Nil = no push was issued (host gone mid-flight):
        // no key is armed and the bounded busy timer remains the clear path.
        if let generation = reconvergeGeneration {
            applyWebEditBusyEvent(.reconvergePushIssued(generation: generation))
        }
        // Every verdict is TERMINAL for this editId (applied | rejected | duplicate |
        // failed): resolve a save/Duplicate parked on it (N3 mailbox +
        // recent-terminal ring; only applied/duplicate let it write) …
        doc.noteEditReachedTerminalState(editId: edit.editId, verdict: outcome)
        // … release a settled detach parked on it (the webview stayed
        // attached for exactly this verdict; the reconverge push is already out) …
        if detachAwaitedEditId == edit.editId {
            finishSettledDetach(generation: detachSettleGeneration)
        }
        // … and tell the viewer, advisorily (fire-and-forget, typeof-guarded).
        host.notifyEditOutcome(editId: edit.editId, outcome: outcome.rawValue)
    }

    func webPreviewHost(_ host: WebPreviewHost, didLog level: String, message: String) {
        NSLog("[mdpreview/doc-web:%@] %@", level, message)
    }

    func webPreviewHost(_ host: WebPreviewHost, didDegradeNetworkPolicy reason: String) {
        guard host === self.host else { return }
        NSLog("[mdpreview] document window DEGRADED: no-network rule list unavailable (%@); CSP remains", reason)
    }
}

// MARK: - Appearance-observing root view

/// `viewDidChangeEffectiveAppearance()` is an NSView hook; the window's root view
/// forwards it so the controller can push `setAppearance` (never NSApp observation —
/// the window's effective appearance is the source of truth, matching the appex).
private final class AppearanceObservingRootView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
