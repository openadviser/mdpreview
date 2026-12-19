#!/usr/bin/env node
/**
 * gen-contract.mjs — generate apple/Shared/BridgeContract.swift from the single
 * source of truth at shared/src/bridge/host-contract.ts.
 *
 * For now this is a deterministic, hand-authored emitter: it parses SCHEMA_VERSION
 * out of the TS contract (so the constant can never silently drift) and emits a
 * fixed Codable Swift mirror whose field names match the TS JSON exactly. A future
 * pass can replace the hand-authored body with a TS-AST-driven emitter without
 * changing this file's contract (read TS in -> write Swift out, idempotent).
 *
 * Usage:  node scripts/gen-contract.mjs
 *         (writes apple/Shared/BridgeContract.swift; prints the path + schema version)
 *
 * ContractTests assert the emitted Swift and the TS schema do not diverge.
 */

import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(SCRIPT_DIR, '..')
const CONTRACT_TS = join(REPO_ROOT, 'shared', 'src', 'bridge', 'host-contract.ts')
const OUT_SWIFT = join(REPO_ROOT, 'apple', 'Shared', 'BridgeContract.swift')
// Field manifest derived from the TS contract — a CI-diffable record of the JSON key
// set per type/message. Lives OUTSIDE any Xcode `sources:` path so it is never compiled
// or bundled. ContractTests hold the matching inline golden fixtures.
const OUT_FIELDS = join(REPO_ROOT, 'apple', 'contract-fields.generated.json')

/** Parse `export const SCHEMA_VERSION = N as const` from the TS source. */
function readSchemaVersion(tsSource) {
  const m = tsSource.match(/export\s+const\s+SCHEMA_VERSION\s*=\s*(\d+)\s+as\s+const/)
  if (!m) {
    throw new Error(`SCHEMA_VERSION not found in ${CONTRACT_TS} — refusing to emit a guessed value.`)
  }
  return Number(m[1])
}

/**
 * Extract a TS `interface Name { … }` body via brace matching (handles both one-line
 * message interfaces and multi-line shapes).
 */
function extractInterfaceBody(ts, name) {
  const head = new RegExp(`export\\s+interface\\s+${name}\\b`)
  const idx = ts.search(head)
  if (idx === -1) throw new Error(`interface ${name} not found in ${CONTRACT_TS}`)
  const open = ts.indexOf('{', idx)
  if (open === -1) throw new Error(`interface ${name} has no body`)
  let depth = 0
  for (let i = open; i < ts.length; i++) {
    if (ts[i] === '{') depth++
    else if (ts[i] === '}') {
      depth--
      if (depth === 0) return ts.slice(open + 1, i)
    }
  }
  throw new Error(`unterminated interface ${name}`)
}

/** Top-level field NAMES of an interface body (comments stripped, `?` dropped). */
function parseFieldNames(body) {
  const noBlock = body.replace(/\/\*[\s\S]*?\*\//g, '')
  const fields = []
  for (const part of noBlock.split(/[\n;]/)) {
    const line = part.replace(/\/\/.*$/, '').trim()
    if (!line) continue
    const m = line.match(/^([A-Za-z_][A-Za-z0-9_]*)\??\s*:/)
    if (m) fields.push(m[1])
  }
  return fields
}

function parseInterfaceFields(ts, name) {
  return parseFieldNames(extractInterfaceBody(ts, name))
}

const setsEqual = (a, b) => a.length === b.length && [...a].sort().join() === [...b].sort().join()

/**
 * The JSON key set the hand-authored BridgeContract.swift mirror encodes/decodes. We
 * VERIFY these against the field names parsed from host-contract.ts so a TS change that
 * isn't mirrored in Swift fails the generator (true anti-drift, not just SCHEMA_VERSION).
 */
const SWIFT_TYPE_FIELDS = {
  ViewState: ['interaction', 'surface'],
  HostCapabilities: ['editing', 'export', 'webToolbar'],
  FlavorProfile: ['gfm', 'obsidian', 'math', 'mermaid', 'preset'],
  ThemeSpec: ['id', 'customCss'],
  RenderSettings: ['frontmatter', 'mathDelimiters'],
  RenderStats: ['renderMs', 'bytes', 'truncated', 'mathCount', 'mermaidCount'],
  RenderResult: ['html', 'sourceHtml', 'needsMermaid', 'mermaidTheme', 'properties', 'stats', 'assetRefs'],
  RenderRequest: [
    'schemaVersion', 'markdown', 'preRendered', 'inputTruncated', 'view', 'capabilities',
    'documentRevision', 'appearance', 'flavorProfile', 'theme', 'settings', 'mermaidTheme',
    'renderToken', 'assetMap',
  ],
}

/** Per-message JSON key set decoded by the Swift `HostMessage` enum (TS name → keys). */
const SWIFT_MESSAGE_FIELDS = {
  ReadyMessage: ['type', 'schemaVersion'],
  RenderedMessage: ['type', 'height', 'hasMermaid', 'durationMs'],
  ErrorMessage: ['type', 'stage', 'message'],
  OpenURLMessage: ['type', 'url'],
  ModeChangedMessage: ['type', 'view'],
  EditAppliedMessage: ['type', 'editId', 'renderToken', 'documentRevision', 'startLine', 'endLine', 'text'],
  EditBlockStartedMessage: ['type', 'start', 'end'],
  EditBlockCancelledMessage: ['type'],
  RequestOpenInAppMessage: ['type'],
  LogMessage: ['type', 'level', 'message'],
}

/**
 * Parse the TS field sets and assert the hand-authored Swift mirror matches. Returns a
 * manifest object keyed by the JSON discriminator (for messages) / type name.
 */
function verifyAndBuildFieldManifest(ts) {
  const drift = []
  const types = {}
  for (const [name, swiftFields] of Object.entries(SWIFT_TYPE_FIELDS)) {
    const tsFields = parseInterfaceFields(ts, name)
    if (!setsEqual(tsFields, swiftFields)) {
      drift.push(`  ${name}: TS=[${tsFields.sort()}] vs Swift=[${[...swiftFields].sort()}]`)
    }
    types[name] = tsFields
  }
  const messages = {}
  for (const [name, swiftFields] of Object.entries(SWIFT_MESSAGE_FIELDS)) {
    const tsFields = parseInterfaceFields(ts, name)
    if (!setsEqual(tsFields, swiftFields)) {
      drift.push(`  ${name}: TS=[${tsFields.sort()}] vs Swift=[${[...swiftFields].sort()}]`)
    }
    messages[name] = tsFields
  }
  if (drift.length > 0) {
    throw new Error(
      `gen-contract: TS↔Swift field drift detected — update BridgeContract.swift ` +
      `(and ContractTests golden fixtures):\n${drift.join('\n')}`,
    )
  }
  return { types, messages }
}

function emitSwift(schemaVersion) {
  return `// BridgeContract.swift
//
// GENERATED by scripts/gen-contract.mjs from shared/src/bridge/host-contract.ts —
// the single source of truth for the mdpreview host <-> web bridge.
//
// DO NOT EDIT BY HAND. Re-run \`node scripts/gen-contract.mjs\` after changing the TS
// contract. Field names mirror the TS JSON exactly so the same JSON round-trips in the
// WKWebView (Path A) and JavaScriptCore (Path B). ContractTests fail the build on drift.

import Foundation

/// Bridge schema version — mirrors SCHEMA_VERSION in host-contract.ts.
/// Bump on ANY breaking change to the shapes below.
enum BridgeContract {
    static let schemaVersion = ${schemaVersion}
}

// MARK: - Enums (raw values match the TS string unions exactly)

enum Appearance: String, Codable {
    case light
    case dark
}

/// What the user is DOING. The QL appex is always \`.reading\` (hard read-only).
enum Interaction: String, Codable {
    case reading
    case editing
}

/// What the user is LOOKING AT.
enum Surface: String, Codable {
    case rendered
    case source
}

enum FrontmatterMode: String, Codable {
    case table
    case raw
    case hidden
}

enum FlavorPreset: String, Codable {
    case smartSuperset = "smart-superset"
    case githubLike = "github-like"
    case commonmarkStrict = "commonmark-strict"
}

enum LogLevel: String, Codable {
    case debug
    case info
    case warn
    case error
}

// MARK: - JSON value (mirrors TS \`unknown\` in frontmatter properties)

/// A minimal JSON value used for \`RenderResult.properties\` (TS \`Record<string, unknown>\`).
enum JSONValue: Codable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported JSON value"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

// MARK: - View model (v2)

/// Orthogonal view model: interaction x surface. All four combinations are legal.
struct ViewState: Codable, Equatable {
    var interaction: Interaction
    var surface: Surface
}

/// What the CURRENT host allows the web layer to do/show.
/// Appex: {false, false, true}. App document window: {true, true, false}.
struct HostCapabilities: Codable, Equatable {
    var editing: Bool
    var export: Bool
    var webToolbar: Bool
}

// MARK: - Composed render inputs

struct FlavorProfile: Codable, Equatable {
    var gfm: Bool
    var obsidian: Bool
    var math: Bool
    var mermaid: Bool
    var preset: FlavorPreset
}

struct ThemeSpec: Codable, Equatable {
    var id: String
    var customCss: String
}

struct RenderSettings: Codable, Equatable {
    var frontmatter: FrontmatterMode
    /// Enabled math delimiters; the locked default set is dollar, double-dollar,
    /// backslash-paren, backslash-bracket, inline code, and a fenced math block.
    var mathDelimiters: [String]
}

// MARK: - Render output

struct RenderStats: Codable, Equatable {
    var renderMs: Double
    var bytes: Int
    var truncated: Bool
    var mathCount: Int
    var mermaidCount: Int
}

struct RenderResult: Codable, Equatable {
    var html: String
    var sourceHtml: String
    var needsMermaid: Bool
    var mermaidTheme: String
    var properties: [String: JSONValue]
    var stats: RenderStats
    var assetRefs: [String]
}

// MARK: - Render request (Native -> Web)

struct RenderRequest: Codable, Equatable {
    var schemaVersion: Int
    /// Omitted from JSON when \`preRendered\` is supplied (Path B).
    var markdown: String?
    /// Always present in JSON: the RenderResult on Path B, or null on Path A.
    var preRendered: RenderResult?
    /// True when the NATIVE host truncated the document before hand-off (size cap);
    /// the renderer mirrors it into \`stats.truncated\`.
    var inputTruncated: Bool
    var view: ViewState
    var capabilities: HostCapabilities
    /// Monotonic revision of the host's canonical document buffer — the authoritative
    /// staleness key for \`editApplied\`. Read-only hosts (appex) always send 0.
    var documentRevision: Int
    var appearance: Appearance
    var flavorProfile: FlavorProfile
    var theme: ThemeSpec
    var settings: RenderSettings
    var mermaidTheme: String
    var renderToken: String
    var assetMap: [String: String]

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case markdown
        case preRendered
        case inputTruncated
        case view
        case capabilities
        case documentRevision
        case appearance
        case flavorProfile
        case theme
        case settings
        case mermaidTheme
        case renderToken
        case assetMap
    }

    init(
        schemaVersion: Int = BridgeContract.schemaVersion,
        markdown: String?,
        preRendered: RenderResult?,
        inputTruncated: Bool,
        view: ViewState,
        capabilities: HostCapabilities,
        documentRevision: Int,
        appearance: Appearance,
        flavorProfile: FlavorProfile,
        theme: ThemeSpec,
        settings: RenderSettings,
        mermaidTheme: String,
        renderToken: String,
        assetMap: [String: String]
    ) {
        self.schemaVersion = schemaVersion
        self.markdown = markdown
        self.preRendered = preRendered
        self.inputTruncated = inputTruncated
        self.view = view
        self.capabilities = capabilities
        self.documentRevision = documentRevision
        self.appearance = appearance
        self.flavorProfile = flavorProfile
        self.theme = theme
        self.settings = settings
        self.mermaidTheme = mermaidTheme
        self.renderToken = renderToken
        self.assetMap = assetMap
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        markdown = try container.decodeIfPresent(String.self, forKey: .markdown)
        preRendered = try container.decodeIfPresent(RenderResult.self, forKey: .preRendered)
        inputTruncated = try container.decode(Bool.self, forKey: .inputTruncated)
        view = try container.decode(ViewState.self, forKey: .view)
        capabilities = try container.decode(HostCapabilities.self, forKey: .capabilities)
        documentRevision = try container.decode(Int.self, forKey: .documentRevision)
        appearance = try container.decode(Appearance.self, forKey: .appearance)
        flavorProfile = try container.decode(FlavorProfile.self, forKey: .flavorProfile)
        theme = try container.decode(ThemeSpec.self, forKey: .theme)
        settings = try container.decode(RenderSettings.self, forKey: .settings)
        mermaidTheme = try container.decode(String.self, forKey: .mermaidTheme)
        renderToken = try container.decode(String.self, forKey: .renderToken)
        assetMap = try container.decode([String: String].self, forKey: .assetMap)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        // markdown is omitted when nil (Path B); preRendered is ALWAYS emitted (null on Path A).
        try container.encodeIfPresent(markdown, forKey: .markdown)
        try container.encode(preRendered, forKey: .preRendered)
        try container.encode(inputTruncated, forKey: .inputTruncated)
        try container.encode(view, forKey: .view)
        try container.encode(capabilities, forKey: .capabilities)
        try container.encode(documentRevision, forKey: .documentRevision)
        try container.encode(appearance, forKey: .appearance)
        try container.encode(flavorProfile, forKey: .flavorProfile)
        try container.encode(theme, forKey: .theme)
        try container.encode(settings, forKey: .settings)
        try container.encode(mermaidTheme, forKey: .mermaidTheme)
        try container.encode(renderToken, forKey: .renderToken)
        try container.encode(assetMap, forKey: .assetMap)
    }
}

// MARK: - Web -> Native messages

/// Decoded form of the \`{ type: ... }\` messages posted to \`webkit.messageHandlers.mdHost\`.
///
/// LINE-RANGE SEMANTICS (locked, v2): \`editApplied.startLine/endLine\` and
/// \`editBlockStarted.start/end\` are 0-based, end-exclusive (\`[start, end)\`),
/// full-document line numbers (frontmatter included).
enum HostMessage: Decodable, Equatable {
    case ready(schemaVersion: Int)
    case rendered(height: Double, hasMermaid: Bool, durationMs: Double)
    case error(stage: String, message: String)
    case openURL(url: String)
    case modeChanged(view: ViewState)
    case editApplied(editId: String, renderToken: String, documentRevision: Int, startLine: Int, endLine: Int, text: String)
    case editBlockStarted(start: Int, end: Int)
    case editBlockCancelled
    case requestOpenInApp
    case log(level: LogLevel, message: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case schemaVersion
        case height
        case hasMermaid
        case durationMs
        case stage
        case message
        case url
        case view
        case editId
        case renderToken
        case documentRevision
        case startLine
        case endLine
        case text
        case start
        case end
        case level
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "ready":
            self = .ready(
                schemaVersion: try container.decode(Int.self, forKey: .schemaVersion)
            )
        case "rendered":
            self = .rendered(
                height: try container.decode(Double.self, forKey: .height),
                hasMermaid: try container.decode(Bool.self, forKey: .hasMermaid),
                durationMs: try container.decode(Double.self, forKey: .durationMs)
            )
        case "error":
            self = .error(
                stage: try container.decode(String.self, forKey: .stage),
                message: try container.decode(String.self, forKey: .message)
            )
        case "openURL":
            self = .openURL(url: try container.decode(String.self, forKey: .url))
        case "modeChanged":
            self = .modeChanged(view: try container.decode(ViewState.self, forKey: .view))
        case "editApplied":
            self = .editApplied(
                editId: try container.decode(String.self, forKey: .editId),
                renderToken: try container.decode(String.self, forKey: .renderToken),
                documentRevision: try container.decode(Int.self, forKey: .documentRevision),
                startLine: try container.decode(Int.self, forKey: .startLine),
                endLine: try container.decode(Int.self, forKey: .endLine),
                text: try container.decode(String.self, forKey: .text)
            )
        case "editBlockStarted":
            self = .editBlockStarted(
                start: try container.decode(Int.self, forKey: .start),
                end: try container.decode(Int.self, forKey: .end)
            )
        case "editBlockCancelled":
            self = .editBlockCancelled
        case "requestOpenInApp":
            self = .requestOpenInApp
        case "log":
            self = .log(
                level: try container.decode(LogLevel.self, forKey: .level),
                message: try container.decode(String.self, forKey: .message)
            )
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown host message type: \\(type)"
            )
        }
    }
}
`
}

function main() {
  const ts = readFileSync(CONTRACT_TS, 'utf8')
  const schemaVersion = readSchemaVersion(ts)

  // Verify the hand-authored Swift field set against the TS source BEFORE emitting,
  // so drift fails fast rather than silently shipping a mismatched mirror.
  const { types, messages } = verifyAndBuildFieldManifest(ts)

  const swift = emitSwift(schemaVersion)
  mkdirSync(dirname(OUT_SWIFT), { recursive: true })
  writeFileSync(OUT_SWIFT, swift)

  const manifest = { schemaVersion, types, messages }
  writeFileSync(OUT_FIELDS, JSON.stringify(manifest, null, 2) + '\n')

  const typeCount = Object.keys(types).length
  const msgCount = Object.keys(messages).length
  process.stdout.write(
    `gen-contract: wrote ${OUT_SWIFT} (schemaVersion=${schemaVersion})\n` +
    `gen-contract: verified ${typeCount} types + ${msgCount} messages against TS; ` +
    `wrote field manifest ${OUT_FIELDS}\n`,
  )
}

main()
