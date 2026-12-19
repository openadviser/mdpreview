//
//  QuickLookHandoff.swift
//  mdpreview — Shared (compiled into the app AND the Quick Look appex)
//
//  Appex-side half of the QL → app handoff (v1.1 plan, "Handoff QL → app") plus the
//  Quick-Look-temp-path classifier BOTH sides need: the appex prefers showing its
//  Open-With banner immediately for a temp copy (the handoff would be rejected), and
//  the app's `PendingOpenHandoff.consume` refuses to open one. The classifier here is
//  the canonical Shared implementation; `PendingOpenHandoff.isQuickLookTemporaryPath`
//  (App-owned) currently keeps an identical copy — a ContractTests parity test pins
//  the two together until the App side can delegate here.
//
//  Foundation-only (APPLICATION_EXTENSION_API_ONLY-safe) and injectable so every
//  decision is headless-tested.
//

import Foundation

enum QuickLookHandoff {

    /// True when the path lies inside a Quick Look temp/cache container. Quick Look
    /// temp copies surface under paths whose components carry the quicklook bundle-id
    /// prefix, e.g.:
    ///   $TMPDIR/com.apple.quicklook.extension.previewUI/…
    ///   ~/Library/Containers/com.apple.quicklook.extension.previewUI/Data/…
    ///   /var/folders/…/C/com.apple.QuickLook.thumbnailcache/…
    /// The match is component-based and case-insensitive (never a raw substring scan);
    /// the LAST component is excluded, so a user FILE named "com.apple.quicklook
    /// notes.md" never matches — only a directory component does.
    static func isQuickLookTemporaryPath(_ path: String) -> Bool {
        let components = (path as NSString).pathComponents.dropLast()
        return components.contains { $0.lowercased().hasPrefix("com.apple.quicklook") }
    }

    /// Best-effort write of the pending-open slot the app's `PendingOpenHandoff.consume`
    /// reads: the file's ABSOLUTE path under `AppGroup.pendingOpenPathKey` (the exact
    /// string format consume expects) plus the write moment under
    /// `AppGroup.pendingOpenTimestampKey`. Never throws — a missing/unprovisioned App
    /// Group (nil defaults) or a non-absolute path degrades to `false`, and the render
    /// path is never disturbed.
    ///
    /// Durability: the write is VERIFIED by read-back
    /// before `true` is returned — the caller only fires the `mdpreview://` app
    /// activation on a verified slot, so the app can never be opened to an empty
    /// handoff (a sandboxed appex whose cfprefsd write silently failed).
    @discardableResult
    static func writePendingOpen(
        path: String,
        at date: Date = Date(),
        defaults: UserDefaults? = AppGroup.defaults
    ) -> Bool {
        // Absolute paths only — mirrors the consume-side guard, so a malformed write
        // can never survive to a `.none` surprise at activation time.
        guard let defaults, path.hasPrefix("/") else { return false }
        defaults.set(path, forKey: AppGroup.pendingOpenPathKey)
        defaults.set(date.timeIntervalSince1970, forKey: AppGroup.pendingOpenTimestampKey)
        // Read-back gate: only a write the consume side will actually see counts.
        return defaults.string(forKey: AppGroup.pendingOpenPathKey) == path
    }

    /// Clears the pending-open slot — BOTH keys together — iff it still holds
    /// `path`. Every appex failure path AFTER a verified write
    /// (nil extension context, `open` completing false) must retract the slot it
    /// just wrote: the activation it promised never happened, and a lingering slot
    /// would be replayed by the app's next unrelated launch (the consume-side TTL
    /// backstops this, but the writer cleans up its own failures first). The path
    /// match guarantees a LATE failure callback can never clobber a slot a newer
    /// preview has since written.
    static func clearPendingOpen(
        path: String,
        defaults: UserDefaults? = AppGroup.defaults
    ) {
        guard let defaults else { return }
        guard defaults.string(forKey: AppGroup.pendingOpenPathKey) == path else { return }
        defaults.removeObject(forKey: AppGroup.pendingOpenPathKey)
        defaults.removeObject(forKey: AppGroup.pendingOpenTimestampKey)
    }

    // MARK: - Open-in-app orchestration (classification BEFORE any write)

    /// What the appex should do after the pending-open slot logic ran.
    enum OpenInAppAction: Equatable {
        /// Quick Look temp copy: NO pending write happened, NO open attempt may
        /// follow — show the Open-With instruction banner only. A pending write for
        /// a transient path would poison the slot for the next real handoff.
        case showBanner
        /// The slot was written AND read-back verified: attempt the best-effort
        /// `mdpreview://open` activation (banner only if THAT reports failure).
        case attemptOpen
        /// The pending write failed or could not be verified (unprovisioned App
        /// Group, dropped write): an activation would open the app to nothing —
        /// show the banner instead.
        case showBannerWriteFailed
    }

    /// The locked ordering of the appex's open-in-app affordance:
    /// 1. classify the previewed path FIRST — a temp copy short-circuits with NO
    ///    write and NO open attempt;
    /// 2. write the pending slot and VERIFY it by read-back;
    /// 3. only then may the caller fire `extensionContext.open`.
    static func prepareOpenInApp(
        path: String,
        at date: Date = Date(),
        defaults: UserDefaults? = AppGroup.defaults
    ) -> OpenInAppAction {
        if isQuickLookTemporaryPath(path) { return .showBanner }
        guard writePendingOpen(path: path, at: date, defaults: defaults) else {
            return .showBannerWriteFailed
        }
        return .attemptOpen
    }
}
