//
//  PendingOpenHandoff.swift
//  mdpreview — App/Document
//
//  App-side half of the QL → app handoff (v1.1 plan, "Handoff QL → app"). The appex
//  (M2a) writes the pending file's absolute path under `AppGroup.pendingOpenPathKey`
//  in the App Group defaults, then fires `mdpreview://open` best-effort. The app's
//  URL handler consumes the path EXACTLY ONCE (read + clear) and refuses to open a
//  Quick Look temp copy — QL sometimes hands the appex a transient copy inside a
//  quicklook container; opening that would edit a file the system deletes. The full
//  affordance UX (instructions sheet) is M2a; the guard + consume land now.
//
//  Foundation-only and injectable so the decision logic is headless-tested.
//

import Foundation

enum PendingOpenHandoff {

    enum Decision: Equatable {
        /// A pending path was present and safe — open this file URL.
        case open(URL)
        /// The pending path lives inside a Quick Look temp container — do NOT open it
        /// (M2a shows Open-With instructions instead); the path is returned for logging.
        case rejectedQuickLookCopy(String)
        /// No pending handoff was recorded (URL fired without a written path, or it
        /// was already consumed).
        case none
    }

    /// Maximum age of a pending-open slot at consume time. The
    /// slot is written moments before the `mdpreview://open` activation fires, so
    /// a healthy handoff is consumed within seconds; 60 s comfortably covers even
    /// a slow cold app launch. Anything older is a STALE slot whose activation
    /// never arrived (dropped open, appex torn down mid-handoff) — opening it on
    /// some unrelated later launch would surprise the user, so it is rejected.
    static let maxSlotAge: TimeInterval = 60

    /// Consumes (reads and CLEARS) the pending-open slot from the App Group defaults
    /// and classifies it. Clearing happens unconditionally — and clears the path AND
    /// its companion timestamp TOGETHER in every branch (leaving
    /// the timestamp behind let it describe a path that no longer exists) — so a
    /// rejected, repeated, or EXPIRED `mdpreview://` activation can never replay a
    /// stale handoff, and no orphaned metadata survives a consume.
    ///
    /// TTL: the slot must carry the writer's timestamp
    /// (`QuickLookHandoff.writePendingOpen` always stamps one) and be no older
    /// than `maxSlotAge` at `now`. A missing timestamp is treated as expired —
    /// only the verified writer stamps one, so its absence means a corrupt or
    /// pre-timestamp slot of unknown age.
    static func consume(defaults: UserDefaults?, now: Date = Date()) -> Decision {
        guard let defaults else { return .none }
        let path = defaults.string(forKey: AppGroup.pendingOpenPathKey)
        let timestamp = defaults.object(forKey: AppGroup.pendingOpenTimestampKey) as? Double
        defaults.removeObject(forKey: AppGroup.pendingOpenPathKey)
        defaults.removeObject(forKey: AppGroup.pendingOpenTimestampKey)
        guard let path, !path.isEmpty else { return .none }
        guard let timestamp,
              now.timeIntervalSince1970 - timestamp <= maxSlotAge else { return .none }
        return decision(forPendingPath: path)
    }

    /// Pure classification of a recorded pending path (split out for tests).
    static func decision(forPendingPath path: String) -> Decision {
        guard path.hasPrefix("/") else { return .none }  // absolute paths only
        if isQuickLookTemporaryPath(path) {
            return .rejectedQuickLookCopy(path)
        }
        return .open(URL(fileURLWithPath: path))
    }

    /// True when the path lies inside a Quick Look temp/cache container. Quick Look
    /// temp copies surface under paths whose components carry the quicklook bundle-id
    /// prefix, e.g.:
    ///   $TMPDIR/com.apple.quicklook.extension.previewUI/…
    ///   ~/Library/Containers/com.apple.quicklook.extension.previewUI/Data/…
    ///   /var/folders/…/C/com.apple.QuickLook.thumbnailcache/…
    /// The match is component-based and case-insensitive (never a raw substring scan,
    /// so a user folder literally named "my com.apple.quicklook notes.md" — a FILE
    /// component — still matches only when it is a DIRECTORY component prefix; the
    /// last component is excluded from the scan).
    static func isQuickLookTemporaryPath(_ path: String) -> Bool {
        let components = (path as NSString).pathComponents.dropLast()
        return components.contains { $0.lowercased().hasPrefix("com.apple.quicklook") }
    }
}
