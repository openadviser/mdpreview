//
//  AssetResolverTests.swift
//  mdpreview — Tests
//
//  Pins the `mdpreview-asset:` reference-normalization policy:
//  the encoded path is decoded EXACTLY once, then a ref is rejected when it is absolute,
//  home-relative, contains an empty segment, or is empty. Nested in-scope refs pass; `..` is
//  confined at resolution time: relative refs resolve from the document's directory (then the
//  vault root inside an Obsidian vault) and must stay inside the scope root.
//

import XCTest
import WebKit

final class AssetResolverTests: XCTestCase {

    private func resolve(_ urlString: String) -> AssetResolver.RefResolution {
        guard let url = URL(string: urlString) else {
            return .reject(reason: "unparseable-test-url", ref: urlString)
        }
        return AssetResolver.normalizeAssetRef(from: url)
    }

    private func assertRejected(_ urlString: String, file: StaticString = #filePath, line: UInt = #line) {
        switch resolve(urlString) {
        case .reject:
            break
        case let .accept(ref):
            XCTFail("expected rejection for \(urlString), got accept(\(ref))", file: file, line: line)
        }
    }

    private func assertAccepted(
        _ urlString: String,
        _ expected: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        switch resolve(urlString) {
        case let .accept(ref):
            XCTAssertEqual(ref, expected, file: file, line: line)
        case let .reject(reason, ref):
            XCTFail("expected accept(\(expected)) for \(urlString), got reject(\(reason), \(ref))",
                    file: file, line: line)
        }
    }

    // MARK: - Rejections

    /// `%2Fetc/passwd` decodes to a leading-slash absolute path — must be rejected.
    func testEncodedAbsolutePathIsRejected() {
        assertRejected("mdpreview-asset://tok/%2Fetc/passwd")
    }

    /// `/%2Ffoo`: drop one real slash, decode the `%2F`, and the result `/foo` is still absolute.
    func testLeadingSlashThenEncodedSlashIsRejected() {
        assertRejected("mdpreview-asset://tok/%2Ffoo")
    }

    /// `..` is NOT a normalization-time rejection: it is resolved lexically against the document
    /// directory and confined to the scope root later (`candidatePaths`). Decoded exactly once.
    func testParentSegmentPassesNormalizationForScopedResolution() {
        assertAccepted("mdpreview-asset://tok/%2e%2e", "..")
        assertAccepted("mdpreview-asset://tok/..%2Fassets%2Fa.png", "../assets/a.png")
    }

    /// A trailing slash leaves a trailing empty segment.
    func testTrailingSlashIsRejected() {
        assertRejected("mdpreview-asset://tok/img/")
    }

    /// An interior empty segment (`a//b`) is rejected.
    func testInteriorEmptySegmentIsRejected() {
        assertRejected("mdpreview-asset://tok/a//b.png")
    }

    /// An empty reference (host only) is rejected.
    func testEmptyRefIsRejected() {
        assertRejected("mdpreview-asset://tok/")
    }

    /// A home-relative `~` prefix is rejected.
    func testHomeRelativeIsRejected() {
        assertRejected("mdpreview-asset://tok/~root/.ssh/id_rsa")
    }

    // MARK: - Acceptances (in-scope nested refs)

    func testNestedRelativeRefIsAccepted() {
        assertAccepted("mdpreview-asset://tok/img/diagram.png", "img/diagram.png")
    }

    func testSingleComponentRefIsAccepted() {
        assertAccepted("mdpreview-asset://tok/cover.jpg", "cover.jpg")
    }

    /// A percent-encoded space decodes once into a normal filename.
    func testEncodedSpaceDecodesOnce() {
        assertAccepted("mdpreview-asset://tok/my%20image.png", "my image.png")
    }

    /// Decode is EXACTLY once: `%252F` -> the literal text `%2F`, NOT a separator/escape.
    func testDoubleEncodedSlashIsNotTreatedAsSeparator() {
        assertAccepted("mdpreview-asset://tok/%252Ffoo.png", "%2Ffoo.png")
    }

    // MARK: - Resolution base + scope containment (pure)

    func testCandidatesOutsideVaultAreNoteRelativeOnly() {
        XCTAssertEqual(
            AssetResolver.candidatePaths(forRef: "img/a.png", documentDirectory: "/d", scopeRoot: "/d"),
            .candidates(["/d/img/a.png"]))
    }

    func testCandidatesInVaultSubfolderAreNoteRelativeThenVaultRelative() {
        XCTAssertEqual(
            AssetResolver.candidatePaths(
                forRef: "img/a.png", documentDirectory: "/v/notes", scopeRoot: "/v"),
            .candidates(["/v/notes/img/a.png", "/v/img/a.png"]))
    }

    /// `../assets/a.png` from `/v/notes` lands inside the vault; its vault-relative twin
    /// (`/assets/a.png`) escapes and is dropped.
    func testParentSiblingInsideVaultIsACandidate() {
        XCTAssertEqual(
            AssetResolver.candidatePaths(
                forRef: "../assets/a.png", documentDirectory: "/v/notes", scopeRoot: "/v"),
            .candidates(["/v/assets/a.png"]))
    }

    func testParentEscapeOutOfScopeIsRejected() {
        for (ref, docDir, scope) in [
            ("../secret.png", "/d", "/d"),                 // plain folder: any climb out escapes
            ("../../outside/secret.png", "/v/notes", "/v"), // climbs above the vault root
            ("../v2/secret.png", "/v", "/v"),               // sibling-prefix dir, not inside `/v`
            ("..", "/d", "/d"),
            ("../../../../../../../etc/passwd", "/v/notes", "/v"),
        ] {
            XCTAssertEqual(
                AssetResolver.candidatePaths(forRef: ref, documentDirectory: docDir, scopeRoot: scope),
                .reject(reason: "parent-escape"), "\(ref) from \(docDir) must not leave \(scope)")
        }
    }

    func testLexicalResolutionCollapsesDotSegments() {
        XCTAssertEqual(AssetResolver.lexicallyResolve("./a/../b/./c.png", against: "/v/n"), "/v/n/b/c.png")
        XCTAssertNil(AssetResolver.lexicallyResolve("../../..", against: "/v"))
    }

    // MARK: - Scheme-handler lifecycle
    //
    // End-to-end serve through the WKURLSchemeHandler entry points with a mock task, validating the
    // reworked terminal-delivery + pre-read byte-reservation flow. The `webView` argument is never
    // touched by the handler, so a bare WKWebView is a sufficient stand-in.

    /// A minimal PNG payload: the 8-byte signature (all the MIME sniffer needs) plus arbitrary bytes.
    private func pngPayload() -> Data {
        Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data("not-a-real-png-body".utf8)
    }

    /// A PNG-signed payload padded to exactly `totalBytes` so byte-budget caps can be exercised with
    /// small (KB-scale) fixtures rather than multi-megabyte files.
    private func pngPayload(totalBytes: Int) -> Data {
        var data = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        if totalBytes > data.count { data.append(Data(repeating: 0x41, count: totalBytes - data.count)) }
        return data
    }

    /// Creates an isolated temp scope directory containing a sibling `doc.md`; returns (scope, docURL).
    private func makeScope() throws -> (scope: URL, doc: URL) {
        let scope = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-assettests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
        let doc = scope.appendingPathComponent("doc.md")
        try Data("# doc".utf8).write(to: doc)
        return (scope, doc)
    }

    /// Drives `start` and waits for exactly one terminal callback (success or failure).
    private func serve(_ resolver: AssetResolver, _ urlString: String) throws -> MockSchemeTask {
        let url = try XCTUnwrap(URL(string: urlString))
        let task = MockSchemeTask(url: url)
        let done = expectation(description: "terminal for \(urlString)")
        task.onTerminal = { done.fulfill() }
        resolver.webView(WKWebView(), start: task)
        wait(for: [done], timeout: 5)
        return task
    }

    func testServesInScopeImageBytesAndMIME() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        let payload = pngPayload()
        try payload.write(to: scope.appendingPathComponent("image.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "TOK") // uppercase → lowercased internally
        let task = try serve(resolver, "mdpreview-asset://tok/image.png")

        XCTAssertTrue(task.finished, "a valid in-scope image must be delivered")
        XCTAssertNil(task.failure)
        XCTAssertEqual(task.response?.mimeType, "image/png")
        XCTAssertEqual(task.body, payload, "the exact sibling bytes are streamed back")
    }

    func testWrongTokenIsRefused() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload().write(to: scope.appendingPathComponent("image.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://wrong-token/image.png")

        XCTAssertNotNil(task.failure, "a token mismatch must fail the task")
        XCTAssertFalse(task.finished)
    }

    func testMissingFileIsRefused() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/does-not-exist.png")

        XCTAssertNotNil(task.failure, "an absent in-scope file must fail the task")
        XCTAssertFalse(task.finished)
    }

    func testNonImageIsRefused() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try Data("just text, no image magic".utf8).write(to: scope.appendingPathComponent("note.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/note.png")

        XCTAssertNotNil(task.failure, "extension is never trusted — non-image bytes are refused")
        XCTAssertFalse(task.finished)
        XCTAssertTrue(
            resolver.blockedReadsSnapshot.contains { $0.reason == "not-an-allowed-image" },
            "the blocked read is recorded for diagnostics"
        )
    }

    // MARK: - Byte budget for growing files
    //
    // The read reserves EACH 64 KB chunk against the caps BEFORE appending — it never accumulates a
    // whole (possibly grown) file and only then checks. These tests drive that loop with small caps.

    /// An oversized file is rejected by the per-file cap (here via the preflight `fstat`); the bytes
    /// never enter the byte budget.
    func testOversizeFileRejectedByPerFileCap() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload(totalBytes: 8 * 1024).write(to: scope.appendingPathComponent("big.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok", maxFileBytes: 1024)
        let task = try serve(resolver, "mdpreview-asset://tok/big.png")

        XCTAssertNotNil(task.failure, "a file over the per-file cap must be refused")
        XCTAssertFalse(task.finished)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "too-large" })
    }

    /// The total-byte budget is enforced PER CHUNK mid-read: a file larger than `maxTotalBytes` (but
    /// within the per-file cap) is aborted as soon as a chunk reservation would breach the budget —
    /// proving the handler does not buffer the whole file before checking.
    func testTotalByteBudgetEnforcedPerChunkMidRead() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        // 200 KB file, 100 KB total budget, 1 MB per-file cap: chunk #1 (64 KB) fits, chunk #2 breaches.
        try pngPayload(totalBytes: 200 * 1024).write(to: scope.appendingPathComponent("big.png"))

        let resolver = AssetResolver(
            documentURL: doc, renderToken: "tok",
            maxFileBytes: 1 << 20, maxTotalBytes: 100 * 1024
        )
        let task = try serve(resolver, "mdpreview-asset://tok/big.png")

        XCTAssertNotNil(task.failure, "exceeding the total-byte budget mid-read must fail the task")
        XCTAssertFalse(task.finished)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "total-bytes-budget" })
    }

    /// A budget-rejected read RELEASES every chunk it reserved, so a later in-budget read still
    /// succeeds. With a 100 KB budget the 90 KB follow-up can only fit if the prior 200 KB attempt's
    /// reservation was refunded — guarding against a leak on the abort path (abort + release).
    func testByteReservationReleasedAfterRejection() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload(totalBytes: 200 * 1024).write(to: scope.appendingPathComponent("big.png"))
        let okPayload = pngPayload(totalBytes: 90 * 1024)
        try okPayload.write(to: scope.appendingPathComponent("ok.png"))

        let resolver = AssetResolver(
            documentURL: doc, renderToken: "tok",
            maxFileBytes: 1 << 20, maxTotalBytes: 100 * 1024
        )

        let rejected = try serve(resolver, "mdpreview-asset://tok/big.png")
        XCTAssertNotNil(rejected.failure, "the oversized read is rejected")

        let accepted = try serve(resolver, "mdpreview-asset://tok/ok.png")
        XCTAssertTrue(accepted.finished, "the prior reservation was released, so this read fits the budget")
        XCTAssertEqual(accepted.body, okPayload)
    }

    // MARK: - Scheme-handler task lifecycle
    //
    // WebKit delivers `start`/`stop` and every `WKURLSchemeTask` callback on the MAIN thread, so a
    // `stop` can never interleave mid-delivery on the real run loop. The handler still re-checks the
    // per-task state before EACH send, so the WebKit invariant "never message a task after `stop`"
    // holds even for the contrived synchronous-re-entrant `stop`, and a terminal is delivered at most
    // once. These tests drive the handler through its main-queue delivery (the test runs on the main
    // thread and `wait(for:)` spins the run loop, so the delivery blocks execute during the wait).

    /// A synchronous re-entrant `stop`, fired the instant the response lands, must (a) not deadlock —
    /// no WebKit method is sent while the registry lock is held — and (b) halt delivery: the
    /// remaining `didReceive(data)`/`didFinish()` are skipped, so the task is never messaged after
    /// `stop` and no terminal is delivered.
    func testReentrantStopMidDeliveryStopsFurtherMessages() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload().write(to: scope.appendingPathComponent("image.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let url = try XCTUnwrap(URL(string: "mdpreview-asset://tok/image.png"))
        let webView = WKWebView() // created on the main thread; the handler never messages it
        let task = MockSchemeTask(url: url)

        let responded = expectation(description: "response delivered; re-entrant stop issued")
        task.onReceiveResponse = {
            resolver.webView(webView, stop: task) // re-entrant stop — must not deadlock
            responded.fulfill()
        }
        resolver.webView(webView, start: task)
        wait(for: [responded], timeout: 5)

        // Let the remainder of the (now-cancelled) delivery block drain on main, then assert.
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)

        XCTAssertFalse(task.finished, "didFinish must not run after a stop")
        XCTAssertNil(task.failure, "no terminal is delivered after a stop")
        XCTAssertEqual(task.terminalCount, 0, "the task is never given a terminal after stop")
        XCTAssertTrue(task.body.isEmpty, "no data is sent after stop")
    }

    /// A `stop` arriving AFTER a clean terminal must be a no-op — never a second WebKit message
    /// (exactly-once terminal; a finished task is never messaged again).
    func testStopAfterFinishDeliversNoSecondTerminal() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload().write(to: scope.appendingPathComponent("image.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/image.png")
        XCTAssertTrue(task.finished)
        XCTAssertEqual(task.terminalCount, 1, "exactly one terminal on a clean serve")

        resolver.webView(WKWebView(), stop: task) // late stop, after the terminal
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 5)

        XCTAssertEqual(task.terminalCount, 1, "stop after finish must not deliver a second terminal")
    }

    // MARK: - Off-main `stop` ordering
    //
    // WebKit *should* deliver `stop` on the main thread, but the handler must not RELY on it: an
    // off-main `stop` could otherwise flip a task to `.cancelled` in the window between a delivery
    // block's `canSendNonTerminal` lock-release and its `task.didReceive(...)` send, messaging the
    // task AFTER `stop`. The handler routes cancellation onto the main/delivery queue, so `stop` can never
    // interleave a delivery block.

    /// Fire a `stop` from a BACKGROUND thread mid-delivery (the instant the response lands). With
    /// main-queue stop routing the off-main `stop` serializes onto main, so it cannot run until the
    /// in-flight delivery block finishes: the full response+data+finish are delivered exactly once, the late stop adds no
    /// second terminal, and the background `stop` returns without deadlock (an expectation guards the
    /// hang case). Without that routing the off-main `stop` would set `.cancelled` concurrently and halt
    /// delivery part-way — no terminal would fire and this test would time out / fail.
    func testOffMainStopDuringDeliveryDoesNotInterleave() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        let payload = pngPayload()
        try payload.write(to: scope.appendingPathComponent("image.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let url = try XCTUnwrap(URL(string: "mdpreview-asset://tok/image.png"))
        let webView = WKWebView() // main-thread init; the handler never messages it
        let task = MockSchemeTask(url: url)

        let terminal = expectation(description: "exactly-one terminal delivered")
        task.onTerminal = { terminal.fulfill() }

        let stopReturned = expectation(description: "background stop returned (no deadlock)")
        task.onReceiveResponse = {
            // We are on MAIN, inside the delivery block (didReceive(response) just landed). Fire a
            // stop from a BACKGROUND thread and give it time to reach its `main.sync` barrier; with
            // main-queue routing it cannot run until this block returns, so the remaining sends
            // proceed normally.
            let running = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                running.signal()
                resolver.webView(webView, stop: task) // off-main → main.sync; blocks until main frees
                stopReturned.fulfill()
            }
            running.wait()                      // ensure the background work item is executing
            Thread.sleep(forTimeInterval: 0.05) // let it block on main.sync (still can't run on main)
        }

        resolver.webView(webView, start: task)
        wait(for: [terminal, stopReturned], timeout: 5)

        XCTAssertTrue(task.finished, "delivery completes despite the off-main stop racing it")
        XCTAssertNil(task.failure)
        XCTAssertEqual(task.terminalCount, 1, "exactly one terminal; the late off-main stop adds none")
        XCTAssertEqual(task.body, payload, "the full body is delivered with no send-after-stop gap")
        XCTAssertEqual(task.response?.mimeType, "image/png")
    }

    // MARK: - Obsidian vault: note-relative resolution inside the vault scope

    /// Builds `vault/.obsidian/` + `vault/notes/note.md` (+ a sibling `outside/` dir); returns paths.
    private func makeVault() throws -> (parent: URL, vault: URL, doc: URL, outside: URL) {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-vaulttests-\(UUID().uuidString)", isDirectory: true)
        let vault = parent.appendingPathComponent("vault", isDirectory: true)
        let outside = parent.appendingPathComponent("outside", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: vault.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)
        try fm.createDirectory(at: vault.appendingPathComponent("notes"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let doc = vault.appendingPathComponent("notes/note.md")
        try Data("# note".utf8).write(to: doc)
        return (parent, vault, doc, outside)
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    /// `img/a.png` in a subfolder note resolves from the NOTE's folder, even when the vault root
    /// has a same-named file (the note-relative file wins).
    func testVaultSubfolderNoteResolvesRelativeToNote() throws {
        let (parent, vault, doc, _) = try makeVault()
        defer { try? FileManager.default.removeItem(at: parent) }
        let noteLocal = pngPayload(totalBytes: 64)
        try write(noteLocal, to: vault.appendingPathComponent("notes/img/a.png"))
        try write(pngPayload(totalBytes: 96), to: vault.appendingPathComponent("img/a.png"))

        let task = try serve(AssetResolver(documentURL: doc, renderToken: "tok"),
                             "mdpreview-asset://tok/img%2Fa.png")
        XCTAssertTrue(task.finished)
        XCTAssertEqual(task.body, noteLocal, "the note-relative file is served, not the vault-root one")
    }

    /// `../assets/a.png` reaches a sibling folder that is still inside the vault.
    func testVaultParentSiblingIsServed() throws {
        let (parent, vault, doc, _) = try makeVault()
        defer { try? FileManager.default.removeItem(at: parent) }
        let payload = pngPayload()
        try write(payload, to: vault.appendingPathComponent("assets/a.png"))

        let task = try serve(AssetResolver(documentURL: doc, renderToken: "tok"),
                             "mdpreview-asset://tok/..%2Fassets%2Fa.png")
        XCTAssertTrue(task.finished)
        XCTAssertEqual(task.body, payload)
    }

    /// Obsidian's vault-relative style: absent next to the note, present from the vault root.
    func testVaultRootRelativeFallback() throws {
        let (parent, vault, doc, _) = try makeVault()
        defer { try? FileManager.default.removeItem(at: parent) }
        let payload = pngPayload()
        try write(payload, to: vault.appendingPathComponent("attachments/a.png"))

        let task = try serve(AssetResolver(documentURL: doc, renderToken: "tok"),
                             "mdpreview-asset://tok/attachments%2Fa.png")
        XCTAssertTrue(task.finished)
        XCTAssertEqual(task.body, payload)
    }

    /// Climbing above the vault root is refused before any file is opened.
    func testVaultParentEscapeIsRefused() throws {
        let (parent, _, doc, outside) = try makeVault()
        defer { try? FileManager.default.removeItem(at: parent) }
        try write(pngPayload(), to: outside.appendingPathComponent("secret.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/..%2F..%2Foutside%2Fsecret.png")
        XCTAssertNotNil(task.failure)
        XCTAssertFalse(task.finished)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "parent-escape" })
    }

    /// Outside a vault the scope is the document folder, so any `..` that leaves it is refused.
    func testPlainFolderParentEscapeIsRefused() throws {
        let (parent, _, _, outside) = try makeVault()
        defer { try? FileManager.default.removeItem(at: parent) }
        try write(pngPayload(), to: outside.appendingPathComponent("secret.png"))
        let doc = outside.appendingPathComponent("sub/doc.md")
        try write(Data("# doc".utf8), to: doc)

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/..%2Fsecret.png")
        XCTAssertNotNil(task.failure)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "parent-escape" })
    }

    /// A directory symlink inside the vault that points outside it is still caught by the
    /// realpath re-check of the opened file.
    func testVaultSymlinkedDirectoryEscapeIsRefused() throws {
        let (parent, vault, doc, outside) = try makeVault()
        defer { try? FileManager.default.removeItem(at: parent) }
        try write(pngPayload(), to: outside.appendingPathComponent("secret.png"))
        try FileManager.default.createSymbolicLink(
            at: vault.appendingPathComponent("notes/link"), withDestinationURL: outside)

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/link%2Fsecret.png")
        XCTAssertNotNil(task.failure)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "escapes-scope" })
    }

    // MARK: - Descriptor primitive: non-regular files, terminal symlinks, permission errors

    /// A named pipe must be refused promptly: the open is non-blocking and `fstat` rejects any
    /// non-regular file, so a FIFO never pins an IO worker or a read slot.
    func testFIFOIsRefusedWithoutBlocking() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        let fifo = scope.appendingPathComponent("pipe.png")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/pipe.png")
        XCTAssertNotNil(task.failure)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "not-a-file" })
    }

    /// A symlink as the FINAL path component is refused (O_NOFOLLOW), even when it points to a
    /// valid image inside the scope.
    func testTerminalSymlinkIsRefused() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload().write(to: scope.appendingPathComponent("real.png"))
        try FileManager.default.createSymbolicLink(
            at: scope.appendingPathComponent("link.png"),
            withDestinationURL: scope.appendingPathComponent("real.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/link.png")
        XCTAssertNotNil(task.failure)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "open-failed" })
    }

    /// An existing but unreadable note-relative file is a final refusal: it must NOT fall back to
    /// a same-named vault-root file (only ENOENT/ENOTDIR move on to the next candidate).
    func testPermissionDeniedNoteRelativeFileDoesNotFallBackToVaultRoot() throws {
        let (parent, vault, doc, _) = try makeVault()
        defer { try? FileManager.default.removeItem(at: parent) }
        let noteLocal = vault.appendingPathComponent("notes/img/a.png")
        try write(pngPayload(totalBytes: 64), to: noteLocal)
        try write(pngPayload(totalBytes: 96), to: vault.appendingPathComponent("img/a.png"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: noteLocal.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: noteLocal.path)
        }

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        let task = try serve(resolver, "mdpreview-asset://tok/img%2Fa.png")
        XCTAssertNotNil(task.failure, "EACCES on the note-relative file is final")
        XCTAssertTrue(task.body.isEmpty, "the vault-root file is never served instead")
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "open-failed" })
    }

    /// `readBounded` reads at most cap+1 bytes from the validated descriptor: a file that grows
    /// past the cap AFTER the preflight `fstat` passed is rejected, never buffered whole.
    func testBoundedReadRejectsFileGrownPastCapAfterOpen() throws {
        let (scope, _) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        let file = scope.appendingPathComponent("grow.png")
        try pngPayload(totalBytes: 512).write(to: file)
        let scopePath = AssetResolver.canonicalPath(scope)

        guard case let .opened(fd, size) = AssetResolver.openScopedFile(
            candidates: [scopePath + "/grow.png"], scopeRoot: scopePath, maxFileBytes: 1024)
        else { return XCTFail("an in-scope regular file under the cap must open") }
        defer { close(fd) }
        XCTAssertEqual(size, 512)

        // Grow the file past the cap through a separate handle, after the preflight passed.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0x41, count: 4096))
        try handle.close()

        XCTAssertEqual(AssetResolver.readBounded(fd, maxBytes: 1024), .tooLarge)
    }

    func testBoundedReadReturnsWholeFileWithinCap() throws {
        let (scope, _) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        let payload = pngPayload(totalBytes: 200 * 1024)
        try payload.write(to: scope.appendingPathComponent("ok.png"))
        let scopePath = AssetResolver.canonicalPath(scope)

        guard case let .opened(fd, _) = AssetResolver.openScopedFile(
            candidates: [scopePath + "/ok.png"], scopeRoot: scopePath, maxFileBytes: payload.count)
        else { return XCTFail("an exactly-at-cap file must open") }
        defer { close(fd) }
        XCTAssertEqual(AssetResolver.readBounded(fd, maxBytes: payload.count), .ok(payload))
    }

    // MARK: - Frozen scope root

    /// The scope boundary is the canonical realpath captured ONCE at init. Swapping the scope root to
    /// a symlink pointing elsewhere AFTER init must NOT move the boundary: an asset that would be
    /// "inside" the swapped (symlinked) root still resolves OUTSIDE the frozen root and is rejected.
    /// Without the frozen root (re-resolving the scope per call) the symlink would move the boundary and the file
    /// would be served.
    func testScopeRootFrozenAgainstPostInitSymlinkSwap() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-scopefreeze-\(UUID().uuidString)", isDirectory: true)
        let scope = parent.appendingPathComponent("scope", isDirectory: true)
        let outside = parent.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: scope, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        let doc = scope.appendingPathComponent("doc.md")
        try Data("# doc".utf8).write(to: doc)
        // A valid image OUTSIDE the scope — only the scope check should stand between it and delivery.
        try pngPayload().write(to: outside.appendingPathComponent("secret.png"))

        // Init freezes the canonical realpath of `scope`.
        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")

        // Swap the scope dir for a symlink -> outside. `scope/secret.png` now resolves to
        // `outside/secret.png`; re-resolving the scope per call would (wrongly) move the boundary.
        try FileManager.default.removeItem(at: scope)
        try FileManager.default.createSymbolicLink(at: scope, withDestinationURL: outside)

        let task = try serve(resolver, "mdpreview-asset://tok/secret.png")

        XCTAssertNotNil(task.failure, "the boundary stays pinned to the original realpath — reject")
        XCTAssertFalse(task.finished)
        XCTAssertTrue(
            resolver.blockedReadsSnapshot.contains { $0.reason == "escapes-scope" },
            "the opened file's realpath escapes the FROZEN scope root"
        )
    }

    // MARK: - Canonical frozen root + descriptor-path comparison (no second lookup)

    /// The frozen root is canonicalized ONCE with realpath(3) — the namespace `F_GETPATH`
    /// reports in. The temp dir's `/var/…` spelling (a symlink to `/private/var/…`) is frozen
    /// as `/private/var/…`, and an opened file's descriptor path is inside it as-is.
    func testFreezeScopeCanonicalizesRootInDescriptorNamespace() throws {
        let (scope, doc) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload().write(to: scope.appendingPathComponent("a.png"))

        let frozen = AssetResolver.freezeScope(for: doc)
        let expected = try XCTUnwrap(realpath(scope.path, nil).map { p -> String in
            defer { free(p) }; return String(cString: p)
        })
        XCTAssertEqual(frozen.rootPath, expected)
        XCTAssertEqual(frozen.documentDirectoryPath, expected)
        XCTAssertEqual(AssetResolver(documentURL: doc, renderToken: "tok").frozenScope, frozen)

        let fd = open(frozen.rootPath + "/a.png", O_RDONLY)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertEqual(fcntl(fd, F_GETPATH, &buffer), 0)
        XCTAssertTrue(AssetResolver.isDescriptorPath(String(cString: buffer), inside: frozen.rootPath))
    }

    /// The comparison is purely lexical against the canonical frozen root: paths that name the
    /// SAME file but differ only by symlink spelling are NOT re-resolved — only the canonical
    /// spelling matches. Component-aware (no `/rootX` sibling match) and refuses `..`/`.`/empty
    /// components and relative paths. Nonexistent paths work (no filesystem access at all).
    func testDescriptorPathComparisonUsesCanonicalRootWithoutLookup() {
        let root = "/private/var/mdpreview-nonexistent-\(UUID().uuidString)/scope"
        let aliasRoot = String(root.dropFirst("/private".count)) // `/var/…` symlink spelling

        XCTAssertTrue(AssetResolver.isDescriptorPath(root + "/a.png", inside: root))
        XCTAssertTrue(AssetResolver.isDescriptorPath(root + "/img/a.png", inside: root))
        XCTAssertTrue(AssetResolver.isDescriptorPath(root, inside: root))
        // Same file, symlink spelling: never re-resolved → not inside.
        XCTAssertFalse(AssetResolver.isDescriptorPath(aliasRoot + "/a.png", inside: root))
        XCTAssertFalse(AssetResolver.isDescriptorPath(root + "/a.png", inside: aliasRoot))
        // Component-aware prefix.
        XCTAssertFalse(AssetResolver.isDescriptorPath(root + "X/a.png", inside: root))
        // Non-canonical forms are refused, never interpreted.
        XCTAssertFalse(AssetResolver.isDescriptorPath(root + "/../outside/a.png", inside: root))
        XCTAssertFalse(AssetResolver.isDescriptorPath(root + "/./a.png", inside: root))
        XCTAssertFalse(AssetResolver.isDescriptorPath(root + "//a.png", inside: root))
        XCTAssertFalse(AssetResolver.isDescriptorPath("scope/a.png", inside: root))
        XCTAssertFalse(AssetResolver.isDescriptorPath("", inside: root))
    }

    /// `openScopedFile` compares the descriptor path to the given root WITHOUT re-resolving it:
    /// handed a non-canonical (symlink-spelled `/var/…`) root, an in-scope file is refused —
    /// proof there is no second pathname lookup that could normalize (or be redirected).
    func testOpenScopedFileDoesNotReResolveDescriptorPath() throws {
        let (scope, _) = try makeScope()
        defer { try? FileManager.default.removeItem(at: scope) }
        try pngPayload().write(to: scope.appendingPathComponent("a.png"))
        let canonical = AssetResolver.canonicalPath(scope)
        let alias = scope.standardizedFileURL.path
        try XCTSkipIf(alias == canonical, "temp dir has no symlink alias on this host")

        guard case let .opened(fd, _) = AssetResolver.openScopedFile(
            candidates: [canonical + "/a.png"], scopeRoot: canonical, maxFileBytes: 1 << 20)
        else { return XCTFail("canonical root must accept the in-scope file") }
        close(fd)
        XCTAssertEqual(
            AssetResolver.openScopedFile(
                candidates: [canonical + "/a.png"], scopeRoot: alias, maxFileBytes: 1 << 20),
            .reject(reason: "escapes-scope"))
    }

    /// A `.obsidian` marker created AFTER the scope was frozen does not widen it: the resolver
    /// keeps refusing a vault-sibling read (the frozen scope export also uses).
    func testVaultMarkerCreatedAfterFreezeDoesNotWidenScope() throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("mdpreview-latevault-\(UUID().uuidString)", isDirectory: true)
        let notes = parent.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: parent.appendingPathComponent("assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let doc = notes.appendingPathComponent("note.md")
        try Data("# n".utf8).write(to: doc)
        try pngPayload().write(to: parent.appendingPathComponent("assets/a.png"))

        let resolver = AssetResolver(documentURL: doc, renderToken: "tok")
        try FileManager.default.createDirectory(
            at: parent.appendingPathComponent(".obsidian"), withIntermediateDirectories: true)

        XCTAssertEqual(resolver.frozenScope.rootPath, AssetResolver.canonicalPath(notes))
        let task = try serve(resolver, "mdpreview-asset://tok/..%2Fassets%2Fa.png")
        XCTAssertNotNil(task.failure)
        XCTAssertTrue(resolver.blockedReadsSnapshot.contains { $0.reason == "parent-escape" })
    }
}

/// Thread-safe `WKURLSchemeTask` stand-in: the handler messages it from a background queue, so all
/// observable state is mutated under a lock and the single terminal callback is signalled via `onTerminal`.
final class MockSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest

    private let lock = NSLock()
    private var _response: URLResponse?
    private var _body = Data()
    private var _didFinish = false
    private var _failure: Error?
    private var _terminalCount = 0

    /// Fired exactly once on the first terminal callback (`didFinish` or `didFailWithError`).
    var onTerminal: (() -> Void)?
    /// Fired (outside the mock's lock) when `didReceive(_:URLResponse)` lands — lets a test inject a
    /// synchronous re-entrant `stop(_:)` mid-delivery to prove the handler doesn't deadlock.
    var onReceiveResponse: (() -> Void)?

    init(url: URL) {
        self.request = URLRequest(url: url)
        super.init()
    }

    var response: URLResponse? { lock.lock(); defer { lock.unlock() }; return _response }
    var body: Data { lock.lock(); defer { lock.unlock() }; return _body }
    var finished: Bool { lock.lock(); defer { lock.unlock() }; return _didFinish }
    var failure: Error? { lock.lock(); defer { lock.unlock() }; return _failure }
    /// Count of terminal callbacks (`didFinish` + `didFailWithError`) — proves exactly-once / never
    /// after stop.
    var terminalCount: Int { lock.lock(); defer { lock.unlock() }; return _terminalCount }

    func didReceive(_ response: URLResponse) {
        lock.lock(); _response = response; lock.unlock()
        onReceiveResponse?()
    }
    func didReceive(_ data: Data) { lock.lock(); _body.append(data); lock.unlock() }

    func didFinish() {
        lock.lock(); _didFinish = true; _terminalCount += 1; lock.unlock()
        onTerminal?()
    }

    func didFailWithError(_ error: Error) {
        lock.lock(); _failure = error; _terminalCount += 1; lock.unlock()
        onTerminal?()
    }
}
