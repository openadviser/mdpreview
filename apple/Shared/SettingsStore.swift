//
//  SettingsStore.swift
//  mdpreview — Shared
//
//  Codable JSON settings persisted in the App Group container so the companion app
//  (writer) and the Quick Look appex (reader) stay in sync — closing QLMarkdown's
//  settings-sync gap.
//
//  `lastUsedSurface` persists to appex-LOCAL `UserDefaults` from day one, so we never
//  depend on appex -> App-Group *writes*: a blocked group write is not a functional
//  failure. The app reads the group settings; the appex reads them per preview.
//
//  Settings v2 (v1.1): `defaultMode: ViewMode` became `defaultReadingSurface: Surface`
//  (preview→rendered, source→source). Decoding migrates old blobs; encoding keeps the
//  LEGACY `defaultMode` key populated so a v1 build downgrade still reads its setting.
//  Editing state is never persisted (the appex is hard read-only).
//
//  No AppKit here — compiled into the app-extension target.
//

import Foundation

// MARK: - Legacy v1 mapping

extension Surface {
    /// Maps a v1 `ViewMode` raw value ("preview"/"source") to its v2 surface.
    init?(legacyViewModeRawValue raw: String) {
        switch raw {
        case "preview": self = .rendered
        case "source": self = .source
        default: return nil
        }
    }

    /// The v1 `ViewMode` raw value written back for downgrade safety.
    var legacyViewModeRawValue: String {
        switch self {
        case .rendered: return "preview"
        case .source: return "source"
        }
    }
}

// MARK: - Settings model

/// User-facing settings surfaced by the companion app and consumed by the appex.
/// Composes into the `RenderRequest` sub-models via the helpers below.
struct Settings: Equatable, Codable {
    /// Schema version of this settings blob (for forward-compatible migration).
    var version: Int
    /// Curated theme id, e.g. "github" | "typeset".
    var themeId: String
    /// User custom CSS, injected last so it always wins.
    var customCss: String
    /// Active flavor preset; strict presets disable feature groups in the renderer.
    var flavorPreset: FlavorPreset
    var gfm: Bool
    var obsidian: Bool
    var math: Bool
    var mermaid: Bool
    /// Frontmatter Properties-panel display mode.
    var frontmatter: FrontmatterMode
    /// Default reading surface for a freshly opened preview (v2; was `defaultMode`).
    var defaultReadingSurface: Surface
    /// Enabled math delimiters (locked default set below).
    var mathDelimiters: [String]

    /// Current settings-blob schema version.
    static let currentVersion = 2

    /// Locked default delimiter set: `$ $$ \( \[ ```math`.
    static let defaultMathDelimiters = ["$", "$$", "\\(", "\\[", "```math"]

    /// The delimiters the UI locks ON (`MathDelimiterOption.locked` — the `$`/`$$`
    /// pair can never be toggled off). The decode clamp FORCES them into every
    /// result: a persisted blob missing them (hand-edited/corrupt/newer build)
    /// must not disable the core delimiters the UI promises are always active.
    static let lockedMathDelimiters = ["$", "$$"]

    /// The full supported delimiter set — mirrors SUPPORTED_MATH_DELIMITERS in
    /// viewer-entry.ts. A blob carrying anything else would fail the viewer's request
    /// validation and silently plaintext-fallback, so decode clamps to this set.
    static let supportedMathDelimiters: Set<String> = ["$", "$$", "\\(", "\\[", "```math"]

    /// Curated theme ids shipped in `web/themes/<id>.css` (mirrors the app's
    /// CuratedTheme catalog). An unknown id would 404 the theme stylesheet.
    static let curatedThemeIds: Set<String> = ["github", "typeset"]

    /// A persisted theme id is honoured only when curated; anything else (corrupt blob,
    /// newer build's theme) falls back to the default.
    static func clampedThemeId(_ raw: String) -> String {
        curatedThemeIds.contains(raw) ? raw : Settings.defaults.themeId
    }

    /// Persisted delimiters filtered to the supported set, with the locked-on
    /// `$`/`$$` pair FORCED into the result (de-duped, ahead of the surviving
    /// optional ones in persisted order). An empty or fully-invalid persisted
    /// set falls back to the full locked defaults — the UI never writes one (the
    /// `$`/`$$` pair is locked on), so empty means corruption.
    static func clampedMathDelimiters(_ raw: [String]) -> [String] {
        let filtered = raw.filter { supportedMathDelimiters.contains($0) }
        guard !filtered.isEmpty else { return defaultMathDelimiters }
        return lockedMathDelimiters + filtered.filter { !lockedMathDelimiters.contains($0) }
    }

    init(
        version: Int = Settings.currentVersion,
        themeId: String = "github",
        customCss: String = "",
        flavorPreset: FlavorPreset = .smartSuperset,
        gfm: Bool = true,
        obsidian: Bool = true,
        math: Bool = true,
        mermaid: Bool = true,
        frontmatter: FrontmatterMode = .table,
        defaultReadingSurface: Surface = .rendered,
        mathDelimiters: [String] = Settings.defaultMathDelimiters
    ) {
        self.version = version
        self.themeId = themeId
        self.customCss = customCss
        self.flavorPreset = flavorPreset
        self.gfm = gfm
        self.obsidian = obsidian
        self.math = math
        self.mermaid = mermaid
        self.frontmatter = frontmatter
        self.defaultReadingSurface = defaultReadingSurface
        self.mathDelimiters = mathDelimiters
    }

    /// The defaults (`smart-superset`, github theme, all groups on, rendered surface).
    static let defaults = Settings()
}

extension Settings {
    enum CodingKeys: String, CodingKey {
        case version, themeId, customCss, flavorPreset
        case gfm, obsidian, math, mermaid
        case frontmatter, defaultReadingSurface, mathDelimiters
        /// v1 key, still read (migration) AND written (downgrade safety).
        case legacyDefaultMode = "defaultMode"
    }

    /// Tolerant, per-field decode: every field falls back to its own default, so a
    /// partial, older, or partly-corrupt settings blob never throws and never resets
    /// the *other* valid fields (reliability is wedge #1). Crucially, an UNKNOWN enum
    /// raw value (e.g. a `flavorPreset` written by a newer build) degrades only THAT
    /// field — a `throw` here would otherwise nuke every setting back to defaults.
    /// Decoding always MIGRATES to the current model (`version` is re-stamped): a v1
    /// blob's `defaultMode` maps preview→rendered / source→source.
    init(from decoder: Decoder) throws {
        let d = Settings.defaults
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else {
            self = d
            return
        }
        self.init(
            version: Settings.currentVersion,
            themeId: Self.clampedThemeId(Self.decode(c, .themeId, default: d.themeId)),
            customCss: Self.decode(c, .customCss, default: d.customCss),
            flavorPreset: Self.decodeEnum(c, .flavorPreset, default: d.flavorPreset),
            gfm: Self.decode(c, .gfm, default: d.gfm),
            obsidian: Self.decode(c, .obsidian, default: d.obsidian),
            math: Self.decode(c, .math, default: d.math),
            mermaid: Self.decode(c, .mermaid, default: d.mermaid),
            frontmatter: Self.decodeEnum(c, .frontmatter, default: d.frontmatter),
            defaultReadingSurface: Self.decodeSurface(c, default: d.defaultReadingSurface),
            mathDelimiters: Self.clampedMathDelimiters(
                Self.decode(c, .mathDelimiters, default: d.mathDelimiters))
        )
    }

    /// The v2 key wins when present and valid; otherwise the v1 `defaultMode` key is
    /// migrated (preview→rendered, source→source); otherwise the default.
    private static func decodeSurface(
        _ c: KeyedDecodingContainer<CodingKeys>, default def: Surface
    ) -> Surface {
        if let raw = try? c.decodeIfPresent(String.self, forKey: .defaultReadingSurface),
           let surface = Surface(rawValue: raw) {
            return surface
        }
        if let raw = try? c.decodeIfPresent(String.self, forKey: .legacyDefaultMode),
           let surface = Surface(legacyViewModeRawValue: raw) {
            return surface
        }
        return def
    }

    /// Encodes the v2 shape PLUS the legacy `defaultMode` key, so a downgraded v1
    /// build (tolerant per-field decode) still reads the user's surface choice.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(themeId, forKey: .themeId)
        try c.encode(customCss, forKey: .customCss)
        try c.encode(flavorPreset, forKey: .flavorPreset)
        try c.encode(gfm, forKey: .gfm)
        try c.encode(obsidian, forKey: .obsidian)
        try c.encode(math, forKey: .math)
        try c.encode(mermaid, forKey: .mermaid)
        try c.encode(frontmatter, forKey: .frontmatter)
        try c.encode(defaultReadingSurface, forKey: .defaultReadingSurface)
        try c.encode(defaultReadingSurface.legacyViewModeRawValue, forKey: .legacyDefaultMode)
        try c.encode(mathDelimiters, forKey: .mathDelimiters)
    }

    /// Decode a value, falling back to `def` on a missing key OR a type mismatch
    /// (never throwing — a single bad field must not discard the rest).
    private static func decode<T: Decodable>(
        _ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, default def: T
    ) -> T {
        // `try?` flattens: a missing key OR a decode error both yield nil → default.
        if let value = try? c.decodeIfPresent(T.self, forKey: key) {
            return value
        }
        return def
    }

    /// Decode a string-backed enum, falling back to `def` on a missing key, a type
    /// mismatch, OR an unknown raw value — preserving the other valid fields.
    private static func decodeEnum<T: RawRepresentable & Decodable>(
        _ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, default def: T
    ) -> T where T.RawValue == String {
        // A missing key / non-string value yields nil (→ default); an unknown raw value
        // maps via `init(rawValue:)` and falls back to `def` only for that one field.
        if let raw = try? c.decodeIfPresent(String.self, forKey: key) {
            return T(rawValue: raw) ?? def
        }
        return def
    }
}

// MARK: - RenderRequest composition

extension Settings {
    /// Feature-group flags + active preset, ready for a `RenderRequest`.
    var flavorProfile: FlavorProfile {
        FlavorProfile(gfm: gfm, obsidian: obsidian, math: math, mermaid: mermaid, preset: flavorPreset)
    }

    /// Theme id + custom CSS, ready for a `RenderRequest`.
    var themeSpec: ThemeSpec {
        ThemeSpec(id: themeId, customCss: customCss)
    }

    /// Frontmatter mode + enabled delimiters, ready for a `RenderRequest`.
    var renderSettings: RenderSettings {
        RenderSettings(frontmatter: frontmatter, mathDelimiters: mathDelimiters)
    }
}

// MARK: - Store

/// Reads/writes `Settings` as JSON in the App Group container, plus `lastUsedSurface`
/// in a local `UserDefaults`. All failures degrade to defaults rather than throwing.
final class SettingsStore {
    /// Shared instance wired to the real App Group container + local defaults.
    static let shared = SettingsStore()

    private let fileURL: URL?
    private let modeDefaults: UserDefaults
    private let lastUsedSurfaceKey = "lastUsedSurface"
    /// v1 key, still read (migration) AND written (downgrade safety).
    private let legacyLastUsedModeKey = "lastUsedMode"

    /// Designated initializer. Inject a `fileURL` + `UserDefaults` for testing.
    /// A nil `fileURL` (missing App Group entitlement) makes reads return defaults
    /// and writes no-op (returning `false`).
    init(fileURL: URL?, modeDefaults: UserDefaults) {
        self.fileURL = fileURL
        self.modeDefaults = modeDefaults
    }

    /// Production wiring: App Group JSON + appex-local `UserDefaults.standard`.
    convenience init() {
        self.init(fileURL: AppGroup.settingsFileURL, modeDefaults: .standard)
    }

    /// Whether a backing App Group container is available. When `false` (missing
    /// entitlement / unprovisioned group), `save` no-ops and the appex falls back to
    /// built-in defaults — the UI must surface this so settings don't *look* saved.
    var isAvailable: Bool { fileURL != nil }

    // MARK: Settings

    /// Loads settings, returning `Settings.defaults` if the file is absent/unreadable/corrupt.
    func load() -> Settings {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else {
            return .defaults
        }
        return (try? JSONDecoder().decode(Settings.self, from: data)) ?? .defaults
    }

    /// Persists settings atomically. Returns `false` if there is no container.
    @discardableResult
    func save(_ settings: Settings) -> Bool {
        guard let fileURL else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    // MARK: Last-used surface (appex-local)

    /// User's last-used reading surface, persisted locally. `nil` until first set;
    /// callers fall back to `load().defaultReadingSurface`. Reads migrate the v1
    /// `lastUsedMode` key; writes populate BOTH keys (downgrade safety).
    var lastUsedSurface: Surface? {
        get {
            if let raw = modeDefaults.string(forKey: lastUsedSurfaceKey),
               let surface = Surface(rawValue: raw) {
                return surface
            }
            return modeDefaults.string(forKey: legacyLastUsedModeKey)
                .flatMap(Surface.init(legacyViewModeRawValue:))
        }
        set {
            if let newValue {
                modeDefaults.set(newValue.rawValue, forKey: lastUsedSurfaceKey)
                modeDefaults.set(newValue.legacyViewModeRawValue, forKey: legacyLastUsedModeKey)
            } else {
                modeDefaults.removeObject(forKey: lastUsedSurfaceKey)
                modeDefaults.removeObject(forKey: legacyLastUsedModeKey)
            }
        }
    }

    /// The surface a fresh preview should open on: last-used if present, else the
    /// companion-app default.
    func effectiveReadingSurface() -> Surface {
        lastUsedSurface ?? load().defaultReadingSurface
    }
}
