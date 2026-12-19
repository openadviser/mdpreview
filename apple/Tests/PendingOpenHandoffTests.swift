//
//  PendingOpenHandoffTests.swift
//  mdpreview — Tests
//
//  App-side QL → app handoff: the pending path is consumed EXACTLY ONCE from the
//  (injected) defaults, absolute-path-only, and a Quick Look temp copy is refused —
//  opening one would edit a file the system deletes out from under the user.
//

import XCTest

final class PendingOpenHandoffTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "test.handoff.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: Quick Look temp-copy guard (pure)

    func testQuickLookExtensionTempPathIsDetected() {
        XCTAssertTrue(PendingOpenHandoff.isQuickLookTemporaryPath(
            "/private/var/folders/ab/xyz/T/com.apple.quicklook.extension.previewUI/notes.md"))
    }

    func testQuickLookContainerPathIsDetected() {
        XCTAssertTrue(PendingOpenHandoff.isQuickLookTemporaryPath(
            "/Users/me/Library/Containers/com.apple.quicklook.extension.previewUI/Data/tmp/doc.md"))
    }

    func testQuickLookThumbnailCachePathIsDetectedCaseInsensitively() {
        XCTAssertTrue(PendingOpenHandoff.isQuickLookTemporaryPath(
            "/private/var/folders/ab/xyz/C/com.apple.QuickLook.thumbnailcache/copy.md"))
    }

    func testOrdinaryDocumentPathIsNotDetected() {
        XCTAssertFalse(PendingOpenHandoff.isQuickLookTemporaryPath(
            "/Users/me/Documents/vault/notes.md"))
    }

    func testFileNamedLikeQuickLookIsNotDetected() {
        // Only DIRECTORY components count — a file whose NAME carries the prefix is
        // a legitimate user file.
        XCTAssertFalse(PendingOpenHandoff.isQuickLookTemporaryPath(
            "/Users/me/Documents/com.apple.quicklook notes.md"))
    }

    // MARK: Decision classification (pure)

    func testAbsoluteOrdinaryPathOpens() {
        XCTAssertEqual(
            PendingOpenHandoff.decision(forPendingPath: "/Users/me/notes.md"),
            .open(URL(fileURLWithPath: "/Users/me/notes.md")))
    }

    func testQuickLookPathIsRejected() {
        let path = "/private/var/folders/x/T/com.apple.quicklook.extension.previewUI/n.md"
        XCTAssertEqual(
            PendingOpenHandoff.decision(forPendingPath: path),
            .rejectedQuickLookCopy(path))
    }

    func testRelativePathYieldsNone() {
        XCTAssertEqual(PendingOpenHandoff.decision(forPendingPath: "notes.md"), .none)
    }

    // MARK: Consume-exactly-once (injected defaults)
    //
    // Every consume clears the path AND its companion timestamp TOGETHER:
    // a leftover timestamp would describe a path that no longer exists.

    private func assertSlotFullyCleared(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(defaults.string(forKey: AppGroup.pendingOpenPathKey),
                     "pending path survived consume", file: file, line: line)
        XCTAssertNil(defaults.object(forKey: AppGroup.pendingOpenTimestampKey),
                     "pending timestamp survived consume", file: file, line: line)
    }

    /// A fixed write moment + a consume moment safely inside the TTL window.
    private let writeInstant = 1_750_000_000.0
    private var freshConsumeInstant: Date { Date(timeIntervalSince1970: writeInstant + 5) }

    func testConsumeReadsAndClearsThePendingPathAndTimestamp() {
        defaults.set("/Users/me/notes.md", forKey: AppGroup.pendingOpenPathKey)
        defaults.set(writeInstant, forKey: AppGroup.pendingOpenTimestampKey)

        XCTAssertEqual(
            PendingOpenHandoff.consume(defaults: defaults, now: freshConsumeInstant),
            .open(URL(fileURLWithPath: "/Users/me/notes.md")))
        // A second activation must find nothing — no replay.
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults, now: freshConsumeInstant), .none)
        assertSlotFullyCleared()
    }

    func testConsumeClearsBothKeysEvenWhenRejected() {
        let qlPath = "/var/folders/x/T/com.apple.quicklook.extension.previewUI/n.md"
        defaults.set(qlPath, forKey: AppGroup.pendingOpenPathKey)
        defaults.set(writeInstant, forKey: AppGroup.pendingOpenTimestampKey)

        XCTAssertEqual(
            PendingOpenHandoff.consume(defaults: defaults, now: freshConsumeInstant),
            .rejectedQuickLookCopy(qlPath))
        assertSlotFullyCleared()
    }

    // MARK: TTL — a stale slot is never replayed

    func testConsumeRejectsAnExpiredSlotAndClearsBothKeys() {
        defaults.set("/Users/me/notes.md", forKey: AppGroup.pendingOpenPathKey)
        defaults.set(writeInstant, forKey: AppGroup.pendingOpenTimestampKey)

        // One second past the TTL: the activation this slot promised never came —
        // opening it on this unrelated launch would surprise the user.
        let expired = Date(timeIntervalSince1970: writeInstant + PendingOpenHandoff.maxSlotAge + 1)
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults, now: expired), .none)
        assertSlotFullyCleared()
    }

    func testConsumeAcceptsASlotAtExactlyTheTTLBoundary() {
        defaults.set("/Users/me/notes.md", forKey: AppGroup.pendingOpenPathKey)
        defaults.set(writeInstant, forKey: AppGroup.pendingOpenTimestampKey)

        let atBoundary = Date(timeIntervalSince1970: writeInstant + PendingOpenHandoff.maxSlotAge)
        XCTAssertEqual(
            PendingOpenHandoff.consume(defaults: defaults, now: atBoundary),
            .open(URL(fileURLWithPath: "/Users/me/notes.md")))
        assertSlotFullyCleared()
    }

    func testConsumeRejectsAPathWithoutATimestamp() {
        // Only the verified writer stamps a timestamp; a bare path is a corrupt or
        // pre-timestamp slot of UNKNOWN age — treated as expired, never opened.
        defaults.set("/Users/me/notes.md", forKey: AppGroup.pendingOpenPathKey)
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults), .none)
        assertSlotFullyCleared()
    }

    func testConsumeWithNoPendingPathYieldsNone() {
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults), .none)
        assertSlotFullyCleared()
    }

    func testConsumeWithEmptyPathClearsBothKeysAndYieldsNone() {
        defaults.set("", forKey: AppGroup.pendingOpenPathKey)
        defaults.set(1_750_000_000.0, forKey: AppGroup.pendingOpenTimestampKey)
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults), .none)
        assertSlotFullyCleared()
    }

    func testConsumeClearsAnOrphanedTimestamp() {
        // A timestamp with no path (interrupted old writer) must not linger.
        defaults.set(1_750_000_000.0, forKey: AppGroup.pendingOpenTimestampKey)
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults), .none)
        assertSlotFullyCleared()
    }

    func testConsumeWithNilDefaultsYieldsNone() {
        // Missing App Group container (unprovisioned entitlement) degrades gracefully.
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: nil), .none)
    }
}
