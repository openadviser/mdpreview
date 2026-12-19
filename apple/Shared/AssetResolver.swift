//
//  AssetResolver.swift
//  mdpreview — Shared (compiled into the app AND the Quick Look appex)
//
//  The `mdpreview-asset:` `WKURLSchemeHandler` — the PRIMARY local-asset path (R-A).
//  The renderer rewrites every relative `src`/embed to
//      mdpreview-asset://<render-token>/<encoded-normalized-ref>
//  and this handler streams the sibling bytes on demand under the broad-read entitlement,
//  with NO base64, NO JSON round-trip, NO evaluateJavaScript, and lazy decode.
//
//  Security boundary (one exact v1 policy — R2-F / R2-G), enforced HERE:
//   - bound to exactly ONE preview root + the current render token; any other token is rejected
//     (case-normalized compare — WebKit lowercases URL hosts);
//   - default scope = the document's directory; bounded upward search for the nearest
//     `.obsidian/` ancestor (max-depth ≤ `maxVaultSearchDepth`, stops at home / filesystem root)
//     widens scope to the vault root, else scope stays the document directory. The scope is
//     only the BOUNDARY: a relative ref resolves from the document's own directory (standard
//     Markdown / Obsidian semantics), and inside a vault falls back to the vault root (Obsidian's
//     vault-relative style) only when the note-relative file does not exist;
//   - reject absolute paths (decode the encoded path ONCE, reject leading `/`, `~`, NUL, or
//     empty segments); `..` segments are resolved LEXICALLY against the base directory and the
//     result must stay inside the scope root, else the read is refused as a parent-escape;
//   - TOCTOU-safe open: `open(O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)` (a FIFO cannot block
//     the open), `fstat` the fd (regular files only), obtain the
//     opened vnode's kernel path via `fcntl(F_GETPATH)`, compare it (no second lookup) against
//     the scope root canonicalized ONCE with realpath(3) at freeze time, and read from the
//     fd — never re-open or re-resolve by path;
//   - MIME-sniff every file and enforce an image-type allowlist (extension is never trusted);
//   - serve SVG only as non-scripted data (it is loaded via `<img>`, never inline `<svg>`);
//   - per-file + total byte caps reserved PER 64 KB CHUNK before appending, a concurrent-read
//     cap (fd budget), and a per-task state machine for a WebKit-contract-safe task lifecycle:
//     each task has an `.active`/`.cancelled`/`.finished` entry in an NSLock-guarded
//     registry held only for short critical sections — NEVER during file IO. The read runs
//     off-lock on `ioQueue`; EVERY `WKURLSchemeTask` callback is delivered on the MAIN queue
//     (where WebKit also calls `start`/`stop`), re-checking the entry's state before each
//     send so `stop` and delivery can never interleave — `stop` flips the entry to `.cancelled` and
//     never messages the task, the terminal claim flips it to `.finished` exactly once, and the
//     task is never messaged after `stop` (WebKit forbids messaging a `WKURLSchemeTask` after stop);
//   - every blocked read is logged for diagnostics (locked snapshot accessor).
//

import Foundation
import WebKit

final class AssetResolver: NSObject, WKURLSchemeHandler {

    static let scheme = "mdpreview-asset"

    /// Per-file hard cap; oversized assets are rejected (the renderer shows a placeholder).
    private let maxFileBytes: Int
    /// Total bytes served across this render before further reads are refused.
    private let maxTotalBytes: Int
    /// Concurrent in-flight reads — keeps us well under the appex ~256-fd budget.
    private let maxConcurrentReads: Int
    /// Hard ceiling on the `.obsidian` ancestor walk (internal: also the export
    /// pipeline's default when re-resolving the identical scope — M2b).
    static let maxVaultSearchDepth = 8

    /// Lowercased per-render authority token (compared against the lowercased URL host).
    private let renderToken: String
    /// The scope frozen ONCE at init (see `Scope`). Internal so the HTML export of the same
    /// window reuses exactly this root + base instead of re-discovering them from the document URL.
    let frozenScope: Scope
    /// Canonical realpath of the document's own directory, frozen at init: the base every relative
    /// ref resolves against first.
    private var documentDirectoryPath: String { frozenScope.documentDirectoryPath }
    /// Canonical realpath of the scope root (document dir or detected vault root), frozen ONCE at init. The boundary is pinned to this
    /// immutable string and is NEVER re-resolved per call, so swapping the document dir / vault root
    /// to a symlink after init cannot move the boundary — an opened-outside file is still rejected.
    private var scopeRootPath: String { frozenScope.rootPath }

    /// A frozen asset scope: the boundary + the relative-ref base, both canonicalized with
    /// `realpath(3)` exactly ONCE when frozen — the same path namespace `fcntl(F_GETPATH)`
    /// reports (e.g. `/private/var/…`, on-disk case), so an opened descriptor's path is compared
    /// against `rootPath` with no further filesystem lookup. Never re-resolved after freezing:
    /// a later `.obsidian` marker or symlink swap cannot move either path.
    struct Scope: Equatable, Sendable {
        /// Canonical scope boundary (document directory or detected vault root).
        let rootPath: String
        /// Canonical document directory — the base relative refs resolve against first.
        let documentDirectoryPath: String
    }

    /// Discovers the scope for `documentURL` (document directory, widened to the nearest
    /// `.obsidian/` ancestor) and freezes it: the ONE place discovery + canonicalization run.
    static func freezeScope(for documentURL: URL, maxDepth: Int = AssetResolver.maxVaultSearchDepth) -> Scope {
        Scope(
            rootPath: canonicalPath(resolveScopeRoot(for: documentURL, maxDepth: maxDepth)),
            documentDirectoryPath: canonicalPath(resolveDocumentDirectory(for: documentURL)))
    }

    /// Guards the task registry + diagnostic/budget counters. Held ONLY for short critical sections
    /// (state check/mutation + counter/array ops) — NEVER while reading the file or calling a
    /// `WKURLSchemeTask` method. Every WebKit callback runs on the serial main queue, so the
    /// state check and the send are linearized against `stop` without holding the lock across a send.
    private let lock = NSLock()
    /// Off-lock file IO so a slow/blocking read never stalls a concurrent `stop`/`start`.
    private let ioQueue = DispatchQueue(
        label: "com.openadviser.mdpreview.assetresolver.io",
        attributes: .concurrent
    )

    /// Per-task lifecycle state. `start` registers `.active`; `stop` flips it to `.cancelled`; a
    /// terminal delivery flips it to `.finished` (and removes it). A WebKit method is sent ONLY from
    /// `.active`, so a task that reached `.cancelled`/`.finished` is never messaged again.
    private enum TaskState { case active, cancelled, finished }
    private final class TaskEntry { var state: TaskState = .active }

    // The following are touched ONLY while holding `lock`.
    private var tasks: [ObjectIdentifier: TaskEntry] = [:]
    private var inFlightReads = 0
    private var totalBytesServed = 0
    private var blockedReads: [(reason: String, ref: String)] = []

    /// Run `body` inside the registry's short critical section.
    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }

    /// Locked snapshot of blocked reads (reason → ref) for the self-test.
    var blockedReadsSnapshot: [(reason: String, ref: String)] {
        withLock { blockedReads }
    }

    /// - Parameters:
    ///   - documentURL: the previewed file. Its directory is the default scope.
    ///   - renderToken: the unguessable per-render authority token.
    ///   - maxFileBytes / maxTotalBytes / maxConcurrentReads: byte + fd budgets. Defaults are the
    ///     v1 production caps; tests override them to exercise the per-chunk reservation
    ///     without writing multi-megabyte fixtures.
    init(
        documentURL: URL,
        renderToken: String,
        maxFileBytes: Int = 16 * 1024 * 1024,
        maxTotalBytes: Int = 64 * 1024 * 1024,
        maxConcurrentReads: Int = 8
    ) {
        self.renderToken = renderToken.lowercased()
        self.maxFileBytes = maxFileBytes
        self.maxTotalBytes = maxTotalBytes
        self.maxConcurrentReads = maxConcurrentReads
        // Freeze the canonical scope realpath ONCE: the boundary is pinned here and never
        // re-resolved per call, so a post-init symlink swap of the scope root can't move it.
        self.frozenScope = AssetResolver.freezeScope(for: documentURL)
        super.init()
    }

    // MARK: - WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        // WebKit calls this on the MAIN thread. Register the task as `.active` before dispatching any
        // work so a later `stop` (also on main) can flip it to `.cancelled`.
        let id = ObjectIdentifier(urlSchemeTask)
        withLock { tasks[id] = TaskEntry() }

        guard let url = urlSchemeTask.request.url else {
            finishFailure(urlSchemeTask, id, reason: "missing-url", ref: "")
            return
        }
        // Read off the WebKit-calling thread; every callback is re-dispatched to main for delivery.
        ioQueue.async { self.serve(urlSchemeTask, id: id, url: url) }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        // WebKit *should* call this on the MAIN thread, but that is NOT guaranteed — so ENFORCE it.
        // Cancellation must run on the SAME serial queue as delivery (main): otherwise an
        // off-main `stop` could flip the entry to `.cancelled` in the tiny window between a delivery
        // block's `canSendNonTerminal` lock-release and its `task.didReceive(...)` send, messaging the
        // task AFTER `stop`. Running `cancel` on main orders it w.r.t. the main-queue delivery blocks,
        // so `stop` and any send can never interleave. No deadlock: `main.sync` is reached ONLY from a
        // non-main thread (the `isMainThread` branch handles the on-main re-entrant case). `cancel`
        // only flips the entry to `.cancelled` and NEVER messages the task here; the background
        // read polls `isActive` between chunks, and each delivery block re-checks state before a send.
        let id = ObjectIdentifier(urlSchemeTask)
        if Thread.isMainThread {
            cancel(id)
        } else {
            DispatchQueue.main.sync { cancel(id) }
        }
    }

    /// Flip the task's entry to `.cancelled` (kept until a delivery observes it, then dropped). Runs
    /// on the main/delivery queue so it is linearized against the delivery blocks.
    private func cancel(_ id: ObjectIdentifier) {
        withLock { tasks[id]?.state = .cancelled }
    }

    // MARK: - Serve (runs on `ioQueue`)

    private func serve(_ task: WKURLSchemeTask, id: ObjectIdentifier, url: URL) {
        // 1. Token authority — case-normalized (WebKit lowercases URL hosts).
        guard let host = url.host?.lowercased(), host == renderToken else {
            finishFailure(task, id, reason: "token-mismatch", ref: url.absoluteString)
            return
        }

        // 2. Normalize + validate the reference (pure, unit-tested).
        let ref: String
        switch AssetResolver.normalizeAssetRef(from: url) {
        case let .reject(reason, badRef):
            finishFailure(task, id, reason: reason, ref: badRef)
            return
        case let .accept(value):
            ref = value
        }

        // 3. Concurrency / fd budget.
        guard reserveRead() else {
            finishFailure(task, id, reason: "fd-budget", ref: ref)
            return
        }
        defer { releaseRead() }

        // 4. TOCTOU-safe open: open by path with O_NOFOLLOW, fstat, F_GETPATH realpath re-check.
        let fd: Int32
        switch openValidated(ref: ref) {
        case let .reject(reason, badRef):
            finishFailure(task, id, reason: reason, ref: badRef)
            return
        case let .opened(openedFD):
            fd = openedFD
        }
        defer { close(fd) }

        // 5. Read in 64 KB chunks, reserving EACH chunk against the per-file + total budgets BEFORE
        //    appending — never accumulating the whole (possibly grown) file then checking — and
        //    abandoning early if the task was stopped. The read releases its own reservation on
        //    every failure/cancel path; on success `data.count` bytes stay reserved for delivery.
        let data: Data
        switch readFromFD(fd, fileCap: maxFileBytes, isCancelled: { !self.isActive(id) }) {
        case let .ok(bytes):
            data = bytes
        case .cancelled:
            withLock { tasks[id] = nil } // `stop` set `.cancelled`; drop the entry, never message it
            return // its reservation was already released by the read
        case .tooLarge:
            finishFailure(task, id, reason: "too-large", ref: ref)
            return
        case .budgetExceeded:
            finishFailure(task, id, reason: "total-bytes-budget", ref: ref)
            return
        case .ioError:
            finishFailure(task, id, reason: "read-failed", ref: ref)
            return
        }

        // 6. MIME-sniff — the extension is never trusted.
        guard let mime = Self.sniffImageMIME(data) else {
            releaseBytes(data.count) // not delivered → refund the per-chunk reservation
            finishFailure(task, id, reason: "not-an-allowed-image", ref: ref)
            return
        }

        // 7. Deliver. `finishSuccess` owns the `data.count`-byte reservation: it keeps the bytes
        //    counted on a real delivery and refunds them if the task was stopped before delivery.
        finishSuccess(task, id, url: url, data: data, mime: mime, reservedBytes: data.count)
    }

    // MARK: - Terminal delivery (state checked under `lock`; every WebKit send runs on the main queue)

    /// True iff the task is still `.active`, i.e. safe to send a NON-terminal message. When it is no
    /// longer active (a `stop` set `.cancelled`, or it is already gone) the entry is dropped so a
    /// cancelled task cannot linger in the registry. Called on the main queue, just before a send.
    private func canSendNonTerminal(_ id: ObjectIdentifier) -> Bool {
        withLock {
            if tasks[id]?.state == .active { return true }
            tasks[id] = nil
            return false
        }
    }

    /// Atomically claim the right to deliver the ONE terminal message: succeeds only from `.active`,
    /// then flips the entry to `.finished` and removes it. Any second delivery — or a `stop` — then
    /// finds no active entry and never messages the task (exactly-once terminal; never after stop).
    private func claimTerminal(_ id: ObjectIdentifier) -> Bool {
        withLock {
            guard let entry = tasks[id], entry.state == .active else { tasks[id] = nil; return false }
            entry.state = .finished
            tasks[id] = nil
            return true
        }
    }

    /// Deliver exactly one terminal failure. The reason is recorded regardless of liveness so
    /// diagnostics still capture blocked reads; the WebKit method is sent on the MAIN queue, only
    /// after claiming the task — so a stopped/finished task is never messaged.
    private func finishFailure(_ task: WKURLSchemeTask, _ id: ObjectIdentifier, reason: String, ref: String) {
        withLock { blockedReads.append((reason, ref)) }
        DispatchQueue.main.async {
            guard self.claimTerminal(id) else { return } // stopped/finished → never message it
            task.didFailWithError(URLError(.resourceUnavailable))
        }
    }

    /// Deliver exactly one success terminal on the MAIN queue. `reservedBytes` were counted against
    /// the total budget during the read: they stay counted on a real delivery and are refunded
    /// on any skip/stop. The task's state is re-checked before EACH send, so a `stop` observed
    /// part-way through halts delivery and the task is never messaged after `stop`.
    private func finishSuccess(
        _ task: WKURLSchemeTask,
        _ id: ObjectIdentifier,
        url: URL,
        data: Data,
        mime: String,
        reservedBytes: Int
    ) {
        let response = URLResponse(
            url: url,
            mimeType: mime,
            expectedContentLength: data.count,
            textEncodingName: nil
        )
        DispatchQueue.main.async {
            guard self.canSendNonTerminal(id) else { self.releaseBytes(reservedBytes); return }
            task.didReceive(response)
            guard self.canSendNonTerminal(id) else { self.releaseBytes(reservedBytes); return }
            task.didReceive(data)
            guard self.claimTerminal(id) else { self.releaseBytes(reservedBytes); return }
            task.didFinish()
        }
    }

    // MARK: - Reference normalization (pure — unit-tested)

    enum RefResolution: Equatable {
        case accept(String)
        case reject(reason: String, ref: String)
    }

    /// Maps the encoded path of an `mdpreview-asset://<token>/<encoded-ref>` URL to a normalized
    /// relative reference, or a rejection. The percent-encoded path is decoded EXACTLY
    /// once (so `%252F` stays the literal text `%2F`, not a separator), and a decoded ref is
    /// rejected when it is absolute (`/`), home-relative (`~`), contains an empty segment or NUL,
    /// or is empty. `..` segments pass through: containment is enforced when the ref is resolved
    /// against the document directory (`candidatePaths`), where the scope root is known.
    static func normalizeAssetRef(from url: URL) -> RefResolution {
        // Use the still-encoded path; `url.path` would double-decode an already-decoded value.
        let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""

        // A valid asset URL always carries an absolute-style path ("/<ref>"); anything else is malformed.
        guard encoded.hasPrefix("/") else {
            return .reject(reason: "malformed-path", ref: url.absoluteString)
        }
        // Drop EXACTLY one leading separator, then decode once.
        let oneTrimmed = String(encoded.dropFirst())
        let decoded = oneTrimmed.removingPercentEncoding ?? oneTrimmed

        guard !decoded.isEmpty else { return .reject(reason: "empty-ref", ref: url.absoluteString) }
        // NUL would truncate the POSIX path; reject any embedded NUL outright.
        guard !decoded.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return .reject(reason: "nul-byte", ref: decoded)
        }
        // Post-decode absolute / home rejection (catches `%2F…`, `%7E…`, …).
        guard !decoded.hasPrefix("/") else { return .reject(reason: "absolute-path", ref: decoded) }
        guard !decoded.hasPrefix("~") else { return .reject(reason: "home-escape", ref: decoded) }

        let segments = decoded.split(separator: "/", omittingEmptySubsequences: false)
        for segment in segments where segment.isEmpty {
            return .reject(reason: "empty-segment", ref: decoded)
        }
        return .accept(decoded)
    }

    // MARK: - Resolution base + scope containment (pure — unit-tested; shared with export)

    enum CandidateResolution: Equatable {
        /// Absolute, lexically normalized, in-scope paths to try IN ORDER.
        case candidates([String])
        case reject(reason: String)
    }

    /// Ordered in-scope candidate paths for a normalized relative `ref`:
    ///  1. note-relative — `ref` resolved against the document's own directory (standard Markdown
    ///     and Obsidian semantics: `img/a.png`, `../assets/a.png`);
    ///  2. vault-relative — `ref` resolved against the scope root, which differs from the document
    ///     directory only inside an Obsidian vault (Obsidian's "relative to vault" link style).
    /// `..` is resolved LEXICALLY, so the path handed to `open` carries no `..` for the kernel to
    /// walk through a symlink; each candidate must stay inside `scopeRoot` (the boundary, not the
    /// base). Duplicates are dropped; no in-scope candidate → `parent-escape`. Callers try the next
    /// candidate only when the previous one does not exist, and still re-check the OPENED file's
    /// realpath against the scope, so a symlink inside the scope cannot lead out of it.
    static func candidatePaths(
        forRef ref: String,
        documentDirectory: String,
        scopeRoot: String
    ) -> CandidateResolution {
        var paths: [String] = []
        for base in [documentDirectory, scopeRoot] {
            guard let path = lexicallyResolve(ref, against: base),
                  isInside(path, scopePath: scopeRoot),
                  !paths.contains(path) else { continue }
            paths.append(path)
        }
        return paths.isEmpty ? .reject(reason: "parent-escape") : .candidates(paths)
    }

    /// Appends `ref`'s segments to the absolute `base` path, dropping `.` / empty segments and
    /// popping one component per `..`. Nil when `..` would climb above the filesystem root.
    static func lexicallyResolve(_ ref: String, against base: String) -> String? {
        var components = base.split(separator: "/").map(String.init)
        for segment in ref.split(separator: "/", omittingEmptySubsequences: false) {
            switch segment {
            case "", ".":
                continue
            case "..":
                guard components.popLast() != nil else { return nil }
            default:
                components.append(String(segment))
            }
        }
        return "/" + components.joined(separator: "/")
    }

    // MARK: - TOCTOU-safe open + scope re-validation (shared with export)

    private enum OpenResolution {
        case opened(fd: Int32)
        case reject(reason: String, ref: String)
    }

    /// Resolves `ref` to its ordered in-scope candidates and opens one through the shared
    /// descriptor primitive (`openScopedFile`). On success the caller owns the fd and must
    /// `close` it.
    private func openValidated(ref: String) -> OpenResolution {
        switch Self.candidatePaths(
            forRef: ref, documentDirectory: documentDirectoryPath, scopeRoot: scopeRootPath) {
        case let .reject(reason):
            return .reject(reason: reason, ref: ref)
        case let .candidates(paths):
            switch Self.openScopedFile(
                candidates: paths, scopeRoot: scopeRootPath, maxFileBytes: maxFileBytes) {
            case let .opened(fd, _):
                return .opened(fd: fd)
            case let .reject(reason):
                return .reject(reason: reason, ref: ref)
            }
        }
    }

    /// Outcome of `openScopedFile`. `reason` is one of `not-found`, `open-failed`, `fstat-failed`,
    /// `not-a-file`, `too-large`, `getpath-failed`, `escapes-scope`.
    enum ScopedOpen: Equatable {
        /// The caller owns `fd` and must `close` it. `size` is the preflight `fstat` size.
        case opened(fd: Int32, size: Int)
        case reject(reason: String)
    }

    /// The ONE descriptor-based open both the live preview and the HTML export use:
    ///  - tries `candidates` in order with `open(O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK)` —
    ///    a terminal symlink is refused (ELOOP), and a FIFO/device cannot block the open;
    ///    the next candidate is tried ONLY when this one is absent (`ENOENT`/`ENOTDIR`), any
    ///    other refusal (ELOOP, EACCES, …) is final;
    ///  - `fstat`s the descriptor: must be a regular file within `maxFileBytes` (preflight);
    ///  - re-validates the opened vnode's REAL path (`F_GETPATH`) against the frozen `scopeRoot`,
    ///    defeating any swap between candidate resolution and open. `scopeRoot` MUST already be
    ///    canonical (`canonicalPath`/`freezeScope`): the descriptor's path is compared to it
    ///    directly (`isDescriptorPath`), never re-resolved by pathname — a second lookup could be
    ///    redirected by a concurrent rename/symlink swap to describe a different object;
    ///  - clears `O_NONBLOCK` so the caller reads the same descriptor normally.
    /// Callers read from the returned fd and never re-open by path.
    static func openScopedFile(candidates: [String], scopeRoot: String, maxFileBytes: Int) -> ScopedOpen {
        guard !candidates.isEmpty else { return .reject(reason: "not-found") }
        var fd: Int32 = -1
        for (index, path) in candidates.enumerated() {
            fd = path.withCString { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) }
            if fd >= 0 { break }
            let absent = errno == ENOENT || errno == ENOTDIR
            if !absent { return .reject(reason: "open-failed") }
            if index == candidates.count - 1 { return .reject(reason: "not-found") }
        }
        guard fd >= 0 else { return .reject(reason: "open-failed") }

        var keepOpen = false
        defer { if !keepOpen { close(fd) } }

        var st = stat()
        guard fstat(fd, &st) == 0 else { return .reject(reason: "fstat-failed") }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return .reject(reason: "not-a-file") }
        guard st.st_size <= off_t(maxFileBytes) else { return .reject(reason: "too-large") }

        // Kernel path of the opened vnode (symlinks already resolved by the kernel), compared
        // DIRECTLY against the canonical frozen root — no second by-path lookup that a concurrent
        // rename could redirect. Defeats any swap between candidate resolution and open.
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return .reject(reason: "getpath-failed") }
        guard isDescriptorPath(String(cString: buffer), inside: scopeRoot) else {
            return .reject(reason: "escapes-scope")
        }

        // Regular files ignore O_NONBLOCK, but restore blocking mode so reads behave uniformly.
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
            return .reject(reason: "open-failed")
        }

        keepOpen = true
        return .opened(fd: fd, size: Int(st.st_size))
    }

    enum BoundedRead: Equatable {
        case ok(Data)
        case tooLarge
        case ioError
    }

    /// Reads `fd` to EOF but never more than `maxBytes + 1` bytes: a file that grew past its
    /// preflight size is rejected as `tooLarge` instead of being buffered whole. Used by export
    /// (the live preview's chunked read also reserves each chunk against its total budget).
    static func readBounded(_ fd: Int32, maxBytes: Int) -> BoundedRead {
        var data = Data()
        data.reserveCapacity(min(maxBytes, 1 << 20))
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let want = min(chunkSize, maxBytes + 1 - data.count)
            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, want) }
            if n < 0 {
                if errno == EINTR { continue }
                return .ioError
            }
            if n == 0 { return .ok(data) } // EOF
            data.append(contentsOf: chunk[0..<n])
            if data.count > maxBytes { return .tooLarge }
        }
    }

    /// True iff `candidatePath` is the frozen scope root itself or strictly contained within it.
    /// `scopePath` is the canonical realpath captured ONCE at init (`scopeRootPath`); the scope is
    /// NEVER re-resolved here, so a post-init symlink swap of the scope root can't move the boundary
    /// — an opened file whose realpath escapes the frozen root is rejected. Internal so the export
    /// pipeline applies the identical containment rule.
    static func isInside(_ candidatePath: String, scopePath: String) -> Bool {
        if candidatePath == scopePath { return true }
        let prefix = scopePath.hasSuffix("/") ? scopePath : scopePath + "/"
        return candidatePath.hasPrefix(prefix)
    }

    /// Pure, filesystem-free containment check for a descriptor's `F_GETPATH` result against a
    /// canonical frozen root: component-aware prefix comparison only (`/a/bc` is not inside
    /// `/a/b`). The path is NEVER re-resolved — a symlink-spelled alias of the root (e.g.
    /// `/var/…` for a `/private/var/…` root) does not match; the root must be frozen in the
    /// kernel's namespace (`canonicalPath`). Relative paths and `.`/`..`/empty components (which
    /// `F_GETPATH` never yields) are refused rather than trusted lexically.
    static func isDescriptorPath(_ descriptorPath: String, inside canonicalRoot: String) -> Bool {
        guard descriptorPath.hasPrefix("/"), canonicalRoot.hasPrefix("/") else { return false }
        let components = descriptorPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        if descriptorPath != "/",
           components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) {
            return false
        }
        return isInside(descriptorPath, scopePath: canonicalRoot)
    }

    /// Document directory by default; widened to the nearest `.obsidian/` ancestor (bounded).
    /// Internal (not private) so the export pipeline's `AssetDataURIBuilder` resolves the
    /// SAME scope the live preview streamed from — one policy, never re-derived (M2b).
    static func resolveScopeRoot(for documentURL: URL, maxDepth: Int = AssetResolver.maxVaultSearchDepth) -> URL {
        let docDir = resolveDocumentDirectory(for: documentURL)
        let home = FileManager.default.homeDirectoryForCurrentUser
            .standardizedFileURL.resolvingSymlinksInPath().path

        var current = docDir
        var depth = 0
        while depth <= maxDepth {
            let obsidian = current.appendingPathComponent(".obsidian", isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: obsidian.path, isDirectory: &isDir), isDir.boolValue {
                return current
            }
            // Stop at home or the filesystem root.
            if current.path == home || current.path == "/" { break }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
            depth += 1
        }
        return docDir
    }

    /// The document's own directory (symlink-resolved): the resolution base for relative refs.
    static func resolveDocumentDirectory(for documentURL: URL) -> URL {
        documentURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
    }

    /// The frozen canonical path form used for every boundary / base comparison: `realpath(3)`,
    /// i.e. the kernel's namespace that `F_GETPATH` reports in (Foundation's
    /// `resolvingSymlinksInPath` strips `/private` and so would not match a descriptor path).
    /// A path that does not exist (an untitled document's never-created temp scope) falls back
    /// to the standardized Foundation form — nothing can be opened inside it anyway.
    static func canonicalPath(_ url: URL) -> String {
        let standardized = url.standardizedFileURL.path
        guard let resolved = realpath(standardized, nil) else {
            return url.resolvingSymlinksInPath().standardizedFileURL.path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // MARK: - Reading + MIME sniffing

    /// Outcome of a chunked, budget-reserving fd read.
    private enum ReadResult {
        /// EOF reached within budget. Exactly `bytes.count` bytes are reserved against the total
        /// budget and are now owned by the caller (delivery keeps them; any other path refunds them).
        case ok(Data)
        case cancelled       // task stopped mid-read; the reservation was already released
        case tooLarge        // running count would exceed the per-file cap (e.g. a grown file)
        case budgetExceeded  // a chunk reservation would breach the total-byte budget
        case ioError
    }

    /// Reads from the validated fd in 64 KB chunks (never re-opening by path). BEFORE appending each
    /// chunk it enforces the per-file cap by the running count and reserves the chunk's bytes against
    /// the total budget — so transient memory across concurrent reads stays bounded by
    /// `maxTotalBytes`, and a file that grew past its preflight `fstat` size cannot be read past the
    /// per-file cap. Between chunks it consults `isCancelled` and abandons the read when the task was
    /// stopped. Every non-`ok` outcome releases whatever this read had reserved.
    private func readFromFD(_ fd: Int32, fileCap: Int, isCancelled: () -> Bool) -> ReadResult {
        var data = Data()
        data.reserveCapacity(min(fileCap, 1 << 20))
        var reserved = 0
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        // Check cancellation every ~1 MB to keep lock contention with `stop` negligible.
        let cancelCheckEvery = 16
        var chunksSinceCheck = 0

        while true {
            if chunksSinceCheck >= cancelCheckEvery {
                if isCancelled() { releaseBytes(reserved); return .cancelled }
                chunksSinceCheck = 0
            }
            chunksSinceCheck += 1

            let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, chunkSize) }
            if n < 0 {
                if errno == EINTR { continue }
                releaseBytes(reserved); return .ioError
            }
            if n == 0 { break } // EOF

            // Per-file cap by running count, BEFORE appending (catches a grown file).
            guard data.count + n <= fileCap else { releaseBytes(reserved); return .tooLarge }
            // Reserve this chunk against the total budget BEFORE appending.
            guard reserveBytes(n) else { releaseBytes(reserved); return .budgetExceeded }
            reserved += n
            data.append(contentsOf: chunk[0..<n])
        }
        return .ok(data) // `reserved == data.count`, now owned by the caller
    }

    /// Returns an allowlisted image MIME from magic bytes (extension is never trusted), or nil.
    /// SVG is allowed only as data served to an `<img>` element (non-scripted in WebKit).
    /// Static + internal so the export pipeline's `AssetDataURIBuilder` applies the SAME
    /// allowlist when re-inlining images as data: URIs (M2b) — never a second sniffer.
    static func sniffImageMIME(_ data: Data) -> String? {
        let b = [UInt8](data.prefix(16))
        guard !b.isEmpty else { return nil }

        func match(_ sig: [UInt8?], at offset: Int = 0) -> Bool {
            guard b.count >= offset + sig.count else { return false }
            for (i, s) in sig.enumerated() {
                if let s, b[offset + i] != s { return false }
            }
            return true
        }

        if match([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if match([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if match([0x47, 0x49, 0x46, 0x38]) { return "image/gif" }
        if match([0x42, 0x4D]) { return "image/bmp" }
        if match([0x49, 0x49, 0x2A, 0x00]) || match([0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
        // RIFF....WEBP
        if match([0x52, 0x49, 0x46, 0x46]) && match([0x57, 0x45, 0x42, 0x50], at: 8) { return "image/webp" }
        // HEIC/HEIF: "....ftypheic" / "ftypheif" / "ftypmif1"
        if match([nil, nil, nil, nil, 0x66, 0x74, 0x79, 0x70]) {
            let brand = String(bytes: b[8..<min(12, b.count)], encoding: .ascii) ?? ""
            if ["heic", "heix", "heif", "mif1", "msf1"].contains(brand) { return "image/heic" }
        }
        // SVG / XML text — sniff a leading `<svg` or `<?xml` (after optional whitespace/BOM).
        if looksLikeSVG(data) { return "image/svg+xml" }
        return nil
    }

    private static func looksLikeSVG(_ data: Data) -> Bool {
        let prefix = data.prefix(512)
        guard let text = String(data: prefix, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return text.hasPrefix("<svg") || (text.hasPrefix("<?xml") && text.contains("<svg"))
    }

    // MARK: - Concurrency / fd + byte budget (all counters guarded by `lock`)

    private func reserveRead() -> Bool {
        withLock {
            guard inFlightReads < maxConcurrentReads else { return false }
            inFlightReads += 1
            return true
        }
    }

    private func releaseRead() {
        withLock { inFlightReads = max(0, inFlightReads - 1) }
    }

    /// Reserve `bytes` against the total-byte budget (called once per chunk, BEFORE appending).
    /// Returns false and reserves nothing when the request would breach `maxTotalBytes`; a zero
    /// request always succeeds.
    private func reserveBytes(_ bytes: Int) -> Bool {
        withLock {
            guard totalBytesServed + bytes <= maxTotalBytes else { return false }
            totalBytesServed += bytes
            return true
        }
    }

    /// Release a (partial) byte reservation on failure / stop / cancellation.
    private func releaseBytes(_ bytes: Int) {
        guard bytes > 0 else { return }
        withLock { totalBytesServed = max(0, totalBytesServed - bytes) }
    }

    /// Liveness snapshot used as the between-chunks cancellation signal during a read.
    private func isActive(_ id: ObjectIdentifier) -> Bool {
        withLock { tasks[id]?.state == .active }
    }
}
