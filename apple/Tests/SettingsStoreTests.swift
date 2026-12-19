//
//  SettingsStoreTests.swift
//  mdpreview — Tests
//
//  Round-trips `Settings` through `SettingsStore`'s App-Group-style JSON file and
//  exercises `lastUsedSurface` (appex-local UserDefaults) + tolerant decode + the
//  v1 → v2 migration (`defaultMode` → `defaultReadingSurface`, `lastUsedMode` →
//  `lastUsedSurface`) including downgrade-safe legacy-key writes.
//

import XCTest

final class SettingsStoreTests: XCTestCase {

    private var tempDir: URL!
    private var fileURL: URL!
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        fileURL = tempDir.appendingPathComponent("settings.json")
        suiteName = "test.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeStore() -> SettingsStore {
        SettingsStore(fileURL: fileURL, modeDefaults: defaults)
    }

    /// A representative v1 blob (as the v1 build wrote it) with an injectable defaultMode.
    private func v1Blob(defaultMode: String?) -> String {
        let modeLine = defaultMode.map { "\"defaultMode\": \"\($0)\"," } ?? ""
        return """
        {
          "version": 1,
          "themeId": "typeset",
          "customCss": "body{}",
          "flavorPreset": "github-like",
          "gfm": true,
          "obsidian": false,
          "math": true,
          "mermaid": true,
          "frontmatter": "raw",
          \(modeLine)
          "mathDelimiters": ["$", "$$"]
        }
        """
    }

    // MARK: Settings round-trip

    func testSaveThenLoadRoundTrips() {
        let store = makeStore()
        var settings = Settings.defaults
        settings.themeId = "typeset"
        settings.customCss = "body { color: red; }"
        settings.flavorPreset = .githubLike
        settings.obsidian = false
        settings.frontmatter = .raw
        settings.defaultReadingSurface = .source
        // Canonical shape: locked-on $/$$ first, then optional ones (the decode
        // clamp normalizes to this — see the clamp tests below).
        settings.mathDelimiters = ["$", "$$", "```math"]

        XCTAssertTrue(store.save(settings))
        let loaded = store.load()
        XCTAssertEqual(loaded, settings)
    }

    func testLoadMissingFileReturnsDefaults() {
        let store = makeStore()
        XCTAssertEqual(store.load(), Settings.defaults)
        XCTAssertEqual(Settings.defaults.version, 2)
        XCTAssertEqual(Settings.defaults.defaultReadingSurface, .rendered)
    }

    func testLoadCorruptFileReturnsDefaults() throws {
        try Data("{ not valid json ".utf8).write(to: fileURL)
        let store = makeStore()
        XCTAssertEqual(store.load(), Settings.defaults)
    }

    func testTolerantDecodeFillsMissingKeys() throws {
        // Only a couple of keys present — the rest must fall back to defaults.
        try Data(#"{"themeId":"typeset","gfm":false}"#.utf8).write(to: fileURL)
        let loaded = makeStore().load()
        XCTAssertEqual(loaded.themeId, "typeset")
        XCTAssertFalse(loaded.gfm)
        XCTAssertEqual(loaded.flavorPreset, .smartSuperset)
        XCTAssertEqual(loaded.frontmatter, .table)
        XCTAssertEqual(loaded.defaultReadingSurface, .rendered)
        XCTAssertEqual(loaded.mathDelimiters, Settings.defaultMathDelimiters)
    }

    func testNilContainerSaveNoOps() {
        let store = SettingsStore(fileURL: nil, modeDefaults: defaults)
        XCTAssertFalse(store.save(.defaults))
        XCTAssertEqual(store.load(), .defaults)
    }

    // MARK: v1 → v2 migration (defaultMode → defaultReadingSurface)

    func testV1BlobWithPreviewMigratesToRendered() throws {
        try Data(v1Blob(defaultMode: "preview").utf8).write(to: fileURL)
        let loaded = makeStore().load()
        XCTAssertEqual(loaded.defaultReadingSurface, .rendered)
        // Decode migrates to the current model: version is re-stamped.
        XCTAssertEqual(loaded.version, 2)
        // The rest of the v1 blob survives untouched.
        XCTAssertEqual(loaded.themeId, "typeset")
        XCTAssertEqual(loaded.flavorPreset, .githubLike)
        XCTAssertFalse(loaded.obsidian)
        XCTAssertEqual(loaded.frontmatter, .raw)
        XCTAssertEqual(loaded.mathDelimiters, ["$", "$$"])
    }

    func testV1BlobWithSourceMigratesToSource() throws {
        try Data(v1Blob(defaultMode: "source").utf8).write(to: fileURL)
        XCTAssertEqual(makeStore().load().defaultReadingSurface, .source)
    }

    func testV1BlobWithMissingDefaultModeFallsBackToDefault() throws {
        try Data(v1Blob(defaultMode: nil).utf8).write(to: fileURL)
        XCTAssertEqual(makeStore().load().defaultReadingSurface, .rendered)
    }

    func testV1BlobWithGarbageDefaultModeFallsBackToDefault() throws {
        try Data(v1Blob(defaultMode: "sideways").utf8).write(to: fileURL)
        let loaded = makeStore().load()
        XCTAssertEqual(loaded.defaultReadingSurface, .rendered)
        // Garbage in ONE field never resets the others (tolerant per-field decode).
        XCTAssertEqual(loaded.themeId, "typeset")
    }

    func testV2KeyWinsOverLegacyKeyWhenBothPresent() throws {
        try Data(#"{"defaultReadingSurface":"source","defaultMode":"preview"}"#.utf8)
            .write(to: fileURL)
        XCTAssertEqual(makeStore().load().defaultReadingSurface, .source)
    }

    func testSaveWritesLegacyDefaultModeKeyForDowngradeSafety() throws {
        var settings = Settings.defaults
        settings.defaultReadingSurface = .source
        XCTAssertTrue(makeStore().save(settings))

        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 2)
        XCTAssertEqual(object["defaultReadingSurface"] as? String, "source")
        // A v1 build reads its own key and keeps the user's choice on downgrade.
        XCTAssertEqual(object["defaultMode"] as? String, "source")

        var rendered = Settings.defaults
        rendered.defaultReadingSurface = .rendered
        XCTAssertTrue(makeStore().save(rendered))
        let object2 = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(object2["defaultMode"] as? String, "preview")
    }

    // MARK: Decode clamps

    func testUnknownThemeIdClampsToDefault() throws {
        try Data(#"{"themeId":"solarized-hax","gfm":false}"#.utf8).write(to: fileURL)
        let loaded = makeStore().load()
        XCTAssertEqual(loaded.themeId, Settings.defaults.themeId)
        // The clamp degrades ONLY that field — siblings survive.
        XCTAssertFalse(loaded.gfm)
    }

    func testCuratedThemeIdsPassTheClamp() throws {
        for id in ["github", "typeset"] {
            try Data(#"{"themeId":"\#(id)"}"#.utf8).write(to: fileURL)
            XCTAssertEqual(makeStore().load().themeId, id)
        }
    }

    func testUnsupportedMathDelimitersAreFilteredOut() throws {
        // A blob carrying delimiters outside the supported set would fail the
        // viewer's request validation and silently plaintext-fallback — decode
        // keeps only the supported ones, normalized locked-first.
        try Data(#"{"mathDelimiters":["$$","%%","$","<math>"]}"#.utf8).write(to: fileURL)
        XCTAssertEqual(makeStore().load().mathDelimiters, ["$", "$$"])
    }

    // MARK: Locked-on delimiters forced by the clamp

    func testLockedDelimitersAreForcedIntoDecodedResult() throws {
        // A blob missing $/$$ (hand-edited or written by a divergent build) must
        // not disable the delimiters the UI locks on.
        try Data(#"{"mathDelimiters":["```math"]}"#.utf8).write(to: fileURL)
        XCTAssertEqual(makeStore().load().mathDelimiters, ["$", "$$", "```math"])
    }

    func testLockedDelimitersAreNotDuplicatedAndComeFirst() throws {
        // Locked pair de-duped and hoisted ahead of the optional ones, whose
        // persisted order is preserved.
        try Data(#"{"mathDelimiters":["\\[","$$","\\(","$"]}"#.utf8).write(to: fileURL)
        XCTAssertEqual(makeStore().load().mathDelimiters, ["$", "$$", "\\[", "\\("])
    }

    func testClampedMathDelimitersForcesLockedPair() {
        XCTAssertEqual(Settings.clampedMathDelimiters(["\\("]), ["$", "$$", "\\("])
        XCTAssertEqual(Settings.clampedMathDelimiters(["$$"]), ["$", "$$"])
        XCTAssertEqual(Settings.clampedMathDelimiters(["$", "$$"]), ["$", "$$"])
        // The full default set is already in canonical shape and passes unchanged.
        XCTAssertEqual(
            Settings.clampedMathDelimiters(Settings.defaultMathDelimiters),
            Settings.defaultMathDelimiters)
        // Locked delimiters must themselves be a subset of the supported set.
        for locked in Settings.lockedMathDelimiters {
            XCTAssertTrue(Settings.supportedMathDelimiters.contains(locked))
        }
    }

    func testEmptyMathDelimitersFallBackToDefaults() throws {
        // The UI locks $/$$ on, so an empty persisted set only means corruption.
        try Data(#"{"mathDelimiters":[]}"#.utf8).write(to: fileURL)
        XCTAssertEqual(makeStore().load().mathDelimiters, Settings.defaultMathDelimiters)
    }

    func testAllInvalidMathDelimitersFallBackToDefaults() throws {
        try Data(#"{"mathDelimiters":["%%","§§"]}"#.utf8).write(to: fileURL)
        XCTAssertEqual(makeStore().load().mathDelimiters, Settings.defaultMathDelimiters)
    }

    func testFullSupportedDelimiterSetSurvivesTheClamp() throws {
        var settings = Settings.defaults
        settings.mathDelimiters = Settings.defaultMathDelimiters
        XCTAssertTrue(makeStore().save(settings))
        XCTAssertEqual(makeStore().load().mathDelimiters, Settings.defaultMathDelimiters)
    }

    // MARK: lastUsedSurface

    func testLastUsedSurfaceRoundTrips() {
        let store = makeStore()
        XCTAssertNil(store.lastUsedSurface)

        store.lastUsedSurface = .source
        XCTAssertEqual(store.lastUsedSurface, .source)

        store.lastUsedSurface = nil
        XCTAssertNil(store.lastUsedSurface)
    }

    func testLastUsedSurfaceMigratesLegacyLastUsedMode() {
        // A v1 appex left "lastUsedMode" behind; the v2 read migrates it.
        defaults.set("preview", forKey: "lastUsedMode")
        XCTAssertEqual(makeStore().lastUsedSurface, .rendered)

        defaults.set("source", forKey: "lastUsedMode")
        XCTAssertEqual(makeStore().lastUsedSurface, .source)

        defaults.set("garbage", forKey: "lastUsedMode")
        XCTAssertNil(makeStore().lastUsedSurface)
    }

    func testLastUsedSurfaceWritesBothKeysAndClearsBoth() {
        let store = makeStore()
        store.lastUsedSurface = .rendered
        XCTAssertEqual(defaults.string(forKey: "lastUsedSurface"), "rendered")
        // Legacy key stays populated (v1 raw value) for downgrade safety.
        XCTAssertEqual(defaults.string(forKey: "lastUsedMode"), "preview")

        store.lastUsedSurface = nil
        XCTAssertNil(defaults.string(forKey: "lastUsedSurface"))
        XCTAssertNil(defaults.string(forKey: "lastUsedMode"))
    }

    func testNewKeyWinsOverLegacyKeyOnRead() {
        defaults.set("rendered", forKey: "lastUsedSurface")
        defaults.set("source", forKey: "lastUsedMode")
        XCTAssertEqual(makeStore().lastUsedSurface, .rendered)
    }

    func testEffectiveReadingSurfaceUsesLastUsedThenDefault() {
        var settings = Settings.defaults
        settings.defaultReadingSurface = .source
        let store = makeStore()
        store.save(settings)

        // No lastUsedSurface yet -> falls back to configured default.
        XCTAssertEqual(store.effectiveReadingSurface(), .source)

        // lastUsedSurface wins once set.
        store.lastUsedSurface = .rendered
        XCTAssertEqual(store.effectiveReadingSurface(), .rendered)
    }

    // MARK: Settings -> RenderRequest composition

    func testCompositionHelpersMapToContract() {
        var settings = Settings.defaults
        settings.themeId = "typeset"
        settings.customCss = "x"
        settings.mermaid = false
        settings.flavorPreset = .commonmarkStrict
        settings.frontmatter = .hidden

        XCTAssertEqual(
            settings.flavorProfile,
            FlavorProfile(gfm: true, obsidian: true, math: true, mermaid: false, preset: .commonmarkStrict))
        XCTAssertEqual(settings.themeSpec, ThemeSpec(id: "typeset", customCss: "x"))
        XCTAssertEqual(
            settings.renderSettings,
            RenderSettings(frontmatter: .hidden, mathDelimiters: Settings.defaultMathDelimiters))
    }
}
