//
//  AppGroup.swift
//  mdpreview — Shared
//
//  App Group container helpers. The `com.apple.security.application-groups`
//  entitlement must be present on BOTH the (unsandboxed) companion app and the
//  sandboxed Quick Look appex — otherwise `containerURL` is nil and the shared
//  `SettingsStore` silently no-ops.
//
//  No AppKit here — this is compiled into the app-extension target.
//

import Foundation

enum AppGroup {
    /// Group identifier shared by app + appex. Must match both entitlement files.
    static let identifier = "group.com.openadviser.mdpreview"

    /// Root of the shared App Group container, or nil if the entitlement is missing
    /// / the group is not provisioned for this target.
    static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }

    /// `UserDefaults` backed by the App Group suite (shared app <-> appex).
    static var defaults: UserDefaults? {
        UserDefaults(suiteName: identifier)
    }

    /// Path of the shared settings JSON blob inside the App Group container.
    static var settingsFileURL: URL? {
        containerURL?.appendingPathComponent("settings.json", isDirectory: false)
    }

    /// App Group `UserDefaults` key carrying the absolute path of the file the appex
    /// asked the app to open (the `mdpreview://open` handoff, v1.1 plan). File identity
    /// travels via the App Group, NEVER in the URL. Written by the appex (M2a, via
    /// `QuickLookHandoff.writePendingOpen`); consumed EXACTLY ONCE by the app's URL
    /// handler (which clears it and guards the Quick-Look-temp-copy case).
    static let pendingOpenPathKey = "pendingOpenPath"

    /// Companion key: `timeIntervalSince1970` of the moment the appex wrote the
    /// pending-open path. Diagnostic/staleness metadata only — the app's consume path
    /// keys off `pendingOpenPathKey` alone today; the writer overwrites BOTH keys on
    /// every handoff so the timestamp can never describe a different path.
    static let pendingOpenTimestampKey = "pendingOpenTimestamp"
}
