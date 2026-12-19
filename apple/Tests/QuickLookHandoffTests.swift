//
//  QuickLookHandoffTests.swift
//  mdpreview — Tests
//
//  Appex-side QL → app handoff (M2a): the Shared pending-slot writer produces EXACTLY
//  the format the app's `PendingOpenHandoff.consume` reads (round-tripped here across
//  both sides' pure logic), degrades to a no-op without an App Group, and the Shared
//  temp-path classifier stays in lockstep with the App-owned copy (parity-pinned until
//  PendingOpenHandoff can delegate to Shared).
//

import XCTest

final class QuickLookHandoffTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        suiteName = "test.qlhandoff.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: Classifier (Shared canonical) + parity with the App-owned copy

    func testClassifierMatrixAndParityWithPendingOpenHandoff() {
        let cases: [(path: String, isTempCopy: Bool)] = [
            ("/private/var/folders/ab/xyz/T/com.apple.quicklook.extension.previewUI/notes.md", true),
            ("/Users/me/Library/Containers/com.apple.quicklook.extension.previewUI/Data/tmp/doc.md", true),
            ("/private/var/folders/ab/xyz/C/com.apple.QuickLook.thumbnailcache/copy.md", true),
            ("/Users/me/Documents/vault/notes.md", false),
            // FILE component carrying the prefix is a legitimate user file.
            ("/Users/me/Documents/com.apple.quicklook notes.md", false),
            ("/Users/me/Desktop/readme.md", false),
        ]
        for (path, isTempCopy) in cases {
            XCTAssertEqual(QuickLookHandoff.isQuickLookTemporaryPath(path), isTempCopy, path)
            // One implementation, two homes for now: the Shared classifier and the
            // App-owned consume-side guard must never diverge.
            XCTAssertEqual(
                QuickLookHandoff.isQuickLookTemporaryPath(path),
                PendingOpenHandoff.isQuickLookTemporaryPath(path),
                "Shared/App classifier parity broken for \(path)")
        }
    }

    // MARK: Pending-slot write format

    func testWritePendingOpenWritesPathAndTimestamp() {
        let date = Date(timeIntervalSince1970: 1_750_000_000)

        XCTAssertTrue(QuickLookHandoff.writePendingOpen(
            path: "/Users/me/notes.md", at: date, defaults: defaults))

        XCTAssertEqual(defaults.string(forKey: AppGroup.pendingOpenPathKey), "/Users/me/notes.md")
        XCTAssertEqual(
            defaults.double(forKey: AppGroup.pendingOpenTimestampKey),
            date.timeIntervalSince1970)
    }

    func testWritePendingOpenOverwritesBothKeys() {
        XCTAssertTrue(QuickLookHandoff.writePendingOpen(
            path: "/Users/me/first.md", at: Date(timeIntervalSince1970: 100), defaults: defaults))
        XCTAssertTrue(QuickLookHandoff.writePendingOpen(
            path: "/Users/me/second.md", at: Date(timeIntervalSince1970: 200), defaults: defaults))

        // The timestamp can never describe a different path than the slot holds.
        XCTAssertEqual(defaults.string(forKey: AppGroup.pendingOpenPathKey), "/Users/me/second.md")
        XCTAssertEqual(defaults.double(forKey: AppGroup.pendingOpenTimestampKey), 200)
    }

    func testWritePendingOpenRejectsRelativePaths() {
        XCTAssertFalse(QuickLookHandoff.writePendingOpen(path: "notes.md", defaults: defaults))
        XCTAssertNil(defaults.string(forKey: AppGroup.pendingOpenPathKey))
        XCTAssertNil(defaults.object(forKey: AppGroup.pendingOpenTimestampKey))
    }

    func testWritePendingOpenWithNilDefaultsIsANoOp() {
        // Missing App Group container (unprovisioned entitlement) degrades gracefully —
        // best-effort by contract, never a throw into the render path.
        XCTAssertFalse(QuickLookHandoff.writePendingOpen(path: "/Users/me/notes.md", defaults: nil))
    }

    // MARK: Read-back gate

    /// UserDefaults whose writes silently vanish — models a sandboxed appex whose
    /// cfprefsd write failed. Reads hit an empty unique suite, so read-back is nil.
    private final class WriteDroppingDefaults: UserDefaults {
        override func set(_ value: Any?, forKey defaultName: String) { /* dropped */ }
        override func set(_ value: Double, forKey defaultName: String) { /* dropped */ }
    }

    func testWritePendingOpenFailsWhenTheWriteDoesNotStick() {
        let dropping = try! XCTUnwrap(WriteDroppingDefaults(suiteName: "test.drop.\(UUID().uuidString)"))
        // The write is dropped: read-back verification must report failure so the
        // caller never fires an app activation on an empty slot.
        XCTAssertFalse(QuickLookHandoff.writePendingOpen(path: "/Users/me/notes.md", defaults: dropping))
        XCTAssertNil(dropping.string(forKey: AppGroup.pendingOpenPathKey))
    }

    // MARK: Open-in-app ordering (classify BEFORE any write)

    func testTempCopyGetsBannerOnlyAndWritesNothing() {
        let qlPath = "/private/var/folders/x/T/com.apple.quicklook.extension.previewUI/n.md"

        XCTAssertEqual(
            QuickLookHandoff.prepareOpenInApp(path: qlPath, defaults: defaults),
            .showBanner)
        // The locked ordering: classification came FIRST, so the slot was NEVER
        // written — no pending path, no timestamp, nothing to poison a later handoff.
        XCTAssertNil(defaults.string(forKey: AppGroup.pendingOpenPathKey))
        XCTAssertNil(defaults.object(forKey: AppGroup.pendingOpenTimestampKey))
        // And the app-side consume finds nothing to replay.
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults), .none)
    }

    func testNormalPathIsWrittenVerifiedThenOpenAttempted() {
        XCTAssertEqual(
            QuickLookHandoff.prepareOpenInApp(
                path: "/Users/me/notes.md",
                at: Date(timeIntervalSince1970: 500),
                defaults: defaults),
            .attemptOpen)
        XCTAssertEqual(defaults.string(forKey: AppGroup.pendingOpenPathKey), "/Users/me/notes.md")
        XCTAssertEqual(defaults.double(forKey: AppGroup.pendingOpenTimestampKey), 500)
    }

    func testUnverifiableWriteYieldsBannerNotOpenAttempt() {
        let dropping = try! XCTUnwrap(WriteDroppingDefaults(suiteName: "test.drop.\(UUID().uuidString)"))
        XCTAssertEqual(
            QuickLookHandoff.prepareOpenInApp(path: "/Users/me/notes.md", defaults: dropping),
            .showBannerWriteFailed)
    }

    func testNilDefaultsYieldsBannerNotOpenAttempt() {
        XCTAssertEqual(
            QuickLookHandoff.prepareOpenInApp(path: "/Users/me/notes.md", defaults: nil),
            .showBannerWriteFailed)
    }

    // MARK: Round-trip with the app-side consume (both halves' pure logic)

    func testRoundTripOrdinaryPathIsConsumedAsOpen() {
        XCTAssertTrue(QuickLookHandoff.writePendingOpen(path: "/Users/me/notes.md", defaults: defaults))

        XCTAssertEqual(
            PendingOpenHandoff.consume(defaults: defaults),
            .open(URL(fileURLWithPath: "/Users/me/notes.md")))
        // Consumed exactly once — the WHOLE slot (path + timestamp) is cleared.
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults), .none)
        XCTAssertNil(defaults.string(forKey: AppGroup.pendingOpenPathKey))
        XCTAssertNil(defaults.object(forKey: AppGroup.pendingOpenTimestampKey))
    }

    func testStaleTempCopySlotFromAnOldWriterIsStillRejectedByTheApp() {
        // The appex no longer writes temp-copy paths, but the app re-guards against
        // a slot written by an older appex build (defense in depth). Consumed inside
        // the TTL window so the temp-copy guard (not expiry) is what rejects it.
        let qlPath = "/private/var/folders/x/T/com.apple.quicklook.extension.previewUI/n.md"
        defaults.set(qlPath, forKey: AppGroup.pendingOpenPathKey)
        defaults.set(123.0, forKey: AppGroup.pendingOpenTimestampKey)

        XCTAssertEqual(
            PendingOpenHandoff.consume(defaults: defaults, now: Date(timeIntervalSince1970: 130)),
            .rejectedQuickLookCopy(qlPath))
        XCTAssertNil(defaults.string(forKey: AppGroup.pendingOpenPathKey))
        XCTAssertNil(defaults.object(forKey: AppGroup.pendingOpenTimestampKey))
    }

    // MARK: Failure-path retraction

    func testClearPendingOpenRemovesBothKeysAfterAVerifiedWrite() {
        // Models the appex failure path: verified write, then the activation fails
        // (nil extension context / open completion false) — the slot is retracted.
        XCTAssertTrue(QuickLookHandoff.writePendingOpen(path: "/Users/me/notes.md", defaults: defaults))

        QuickLookHandoff.clearPendingOpen(path: "/Users/me/notes.md", defaults: defaults)

        XCTAssertNil(defaults.string(forKey: AppGroup.pendingOpenPathKey))
        XCTAssertNil(defaults.object(forKey: AppGroup.pendingOpenTimestampKey))
        XCTAssertEqual(PendingOpenHandoff.consume(defaults: defaults), .none)
    }

    func testClearPendingOpenLeavesANewerSlotIntact() {
        // A LATE failure callback from a superseded preview must not clobber the
        // slot a newer preview has since written — the clear is path-matched.
        XCTAssertTrue(QuickLookHandoff.writePendingOpen(
            path: "/Users/me/newer.md", at: Date(timeIntervalSince1970: 900), defaults: defaults))

        QuickLookHandoff.clearPendingOpen(path: "/Users/me/older.md", defaults: defaults)

        XCTAssertEqual(defaults.string(forKey: AppGroup.pendingOpenPathKey), "/Users/me/newer.md")
        XCTAssertEqual(defaults.double(forKey: AppGroup.pendingOpenTimestampKey), 900)
    }

    func testClearPendingOpenWithNilDefaultsIsANoOp() {
        QuickLookHandoff.clearPendingOpen(path: "/Users/me/notes.md", defaults: nil)
    }
}
