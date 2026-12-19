//
//  ContractTests.swift
//  mdpreview — Tests
//
//  Asserts that `BridgeContract.swift` matches the JS host-contract JSON shape:
//  schemaVersion + the exact field set on `RenderRequest`, and that a sample
//  `RenderResult` / `HostMessage` (as the JS bundle would emit) decodes cleanly.
//  Fails the build on drift.
//

import XCTest

final class ContractTests: XCTestCase {

    // MARK: Helpers

    private func encodeToJSONObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        let object = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(object as? [String: Any])
    }

    private func sampleRequest(pathB: Bool = false) -> RenderRequest {
        let flavor = FlavorProfile(gfm: true, obsidian: true, math: true, mermaid: true, preset: .smartSuperset)
        let theme = ThemeSpec(id: "github", customCss: "")
        let settings = RenderSettings(frontmatter: .table, mathDelimiters: Settings.defaultMathDelimiters)
        return RenderRequest(
            markdown: pathB ? nil : "# Hello",
            preRendered: pathB ? sampleResult() : nil,
            inputTruncated: false,
            view: ViewState(interaction: .reading, surface: .rendered),
            capabilities: HostCapabilities(editing: false, export: false, webToolbar: true),
            documentRevision: 0,
            appearance: .dark,
            flavorProfile: flavor,
            theme: theme,
            settings: settings,
            mermaidTheme: "dark",
            renderToken: "tok-123",
            assetMap: [:])
    }

    private func sampleResult() -> RenderResult {
        RenderResult(
            html: "<p>hi</p>",
            sourceHtml: "<pre>hi</pre>",
            needsMermaid: false,
            mermaidTheme: "dark",
            properties: ["title": .string("Doc")],
            stats: RenderStats(renderMs: 1, bytes: 1, truncated: false, mathCount: 0, mermaidCount: 0),
            assetRefs: [])
    }

    // MARK: Schema version

    func testSchemaVersionIsTwo() {
        XCTAssertEqual(BridgeContract.schemaVersion, 2)
    }

    // MARK: RenderRequest key set

    func testRenderRequestPathAKeysMatchContract() throws {
        let object = try encodeToJSONObject(sampleRequest(pathB: false))
        let expected: Set<String> = [
            "schemaVersion", "markdown", "preRendered", "inputTruncated", "view", "capabilities",
            "documentRevision", "appearance", "flavorProfile", "theme", "settings", "mermaidTheme",
            "renderToken", "assetMap",
        ]
        XCTAssertEqual(Set(object.keys), expected)
        // `preRendered: RenderResult | null` is always present (null on Path A).
        XCTAssertTrue(object["preRendered"] is NSNull)
        XCTAssertEqual(object["inputTruncated"] as? Bool, false)
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
    }

    func testRenderRequestPathBOmitsMarkdownAndCarriesPreRendered() throws {
        let object = try encodeToJSONObject(sampleRequest(pathB: true))
        // `markdown?` omitted when `preRendered` supplied.
        XCTAssertNil(object["markdown"])
        XCTAssertTrue(object["preRendered"] is [String: Any])
    }

    func testNestedSubModelKeysMatchContract() throws {
        let object = try encodeToJSONObject(sampleRequest())

        let view = try XCTUnwrap(object["view"] as? [String: Any])
        XCTAssertEqual(Set(view.keys), ["interaction", "surface"])
        XCTAssertEqual(view["interaction"] as? String, "reading")
        XCTAssertEqual(view["surface"] as? String, "rendered")

        let capabilities = try XCTUnwrap(object["capabilities"] as? [String: Any])
        XCTAssertEqual(Set(capabilities.keys), ["editing", "export", "webToolbar"])
        XCTAssertEqual(capabilities["editing"] as? Bool, false)
        XCTAssertEqual(capabilities["webToolbar"] as? Bool, true)

        XCTAssertEqual(object["documentRevision"] as? Int, 0)

        let flavor = try XCTUnwrap(object["flavorProfile"] as? [String: Any])
        XCTAssertEqual(Set(flavor.keys), ["gfm", "obsidian", "math", "mermaid", "preset"])
        XCTAssertEqual(flavor["preset"] as? String, "smart-superset")

        let theme = try XCTUnwrap(object["theme"] as? [String: Any])
        XCTAssertEqual(Set(theme.keys), ["id", "customCss"])

        let settings = try XCTUnwrap(object["settings"] as? [String: Any])
        XCTAssertEqual(Set(settings.keys), ["frontmatter", "mathDelimiters"])

        XCTAssertEqual(object["appearance"] as? String, "dark")
    }

    func testEnumRawValuesMatchContract() {
        XCTAssertEqual(FlavorPreset.smartSuperset.rawValue, "smart-superset")
        XCTAssertEqual(FlavorPreset.githubLike.rawValue, "github-like")
        XCTAssertEqual(FlavorPreset.commonmarkStrict.rawValue, "commonmark-strict")
        XCTAssertEqual(Appearance.light.rawValue, "light")
        XCTAssertEqual(Appearance.dark.rawValue, "dark")
        XCTAssertEqual(Interaction.reading.rawValue, "reading")
        XCTAssertEqual(Interaction.editing.rawValue, "editing")
        XCTAssertEqual(Surface.rendered.rawValue, "rendered")
        XCTAssertEqual(Surface.source.rawValue, "source")
        XCTAssertEqual(FrontmatterMode.table.rawValue, "table")
        XCTAssertEqual(FrontmatterMode.raw.rawValue, "raw")
        XCTAssertEqual(FrontmatterMode.hidden.rawValue, "hidden")
    }

    func testRenderRequestRoundTrips() throws {
        let original = sampleRequest(pathB: true)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(RenderRequest.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testViewStateAndCapabilitiesRoundTrip() throws {
        for interaction in [Interaction.reading, .editing] {
            for surface in [Surface.rendered, .source] {
                let view = ViewState(interaction: interaction, surface: surface)
                let data = try JSONEncoder().encode(view)
                XCTAssertEqual(try JSONDecoder().decode(ViewState.self, from: data), view)
            }
        }
        let caps = HostCapabilities(editing: true, export: true, webToolbar: false)
        let data = try JSONEncoder().encode(caps)
        XCTAssertEqual(try JSONDecoder().decode(HostCapabilities.self, from: data), caps)
    }

    // MARK: RenderResult decoded as JS emits it

    func testDecodeSampleRenderResultFromJS() throws {
        let json = """
        {
          "html": "<p>hi</p>",
          "sourceHtml": "<pre>hi</pre>",
          "needsMermaid": true,
          "mermaidTheme": "dark",
          "properties": {
            "title": "Doc",
            "tags": ["a", "b"],
            "draft": true,
            "year": 2026,
            "meta": { "nested": null }
          },
          "stats": {
            "renderMs": 12.5,
            "bytes": 42,
            "truncated": false,
            "mathCount": 0,
            "mermaidCount": 1
          },
          "assetRefs": ["img/diagram.png"]
        }
        """
        let result = try JSONDecoder().decode(RenderResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.html, "<p>hi</p>")
        XCTAssertTrue(result.needsMermaid)
        XCTAssertEqual(result.mermaidTheme, "dark")
        XCTAssertEqual(result.assetRefs, ["img/diagram.png"])
        XCTAssertEqual(result.stats.bytes, 42)
        XCTAssertEqual(result.stats.mermaidCount, 1)
        XCTAssertEqual(result.properties["title"], .string("Doc"))
        XCTAssertEqual(result.properties["tags"], .array([.string("a"), .string("b")]))
        XCTAssertEqual(result.properties["draft"], .bool(true))
        XCTAssertEqual(result.properties["year"], .number(2026))
        XCTAssertEqual(result.properties["meta"], .object(["nested": .null]))
    }

    // MARK: HostMessage decoding (Web -> Native, {type:...})

    func testDecodeHostMessages() throws {
        let decoder = JSONDecoder()

        let ready = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"ready","schemaVersion":2}"#.utf8))
        XCTAssertEqual(ready, .ready(schemaVersion: 2))

        let rendered = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"rendered","height":840,"hasMermaid":true,"durationMs":12.5}"#.utf8))
        XCTAssertEqual(rendered, .rendered(height: 840, hasMermaid: true, durationMs: 12.5))

        let error = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"error","stage":"render","message":"boom"}"#.utf8))
        XCTAssertEqual(error, .error(stage: "render", message: "boom"))

        let openURL = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"openURL","url":"https://example.com"}"#.utf8))
        XCTAssertEqual(openURL, .openURL(url: "https://example.com"))

        let modeChanged = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"modeChanged","view":{"interaction":"reading","surface":"source"}}"#.utf8))
        XCTAssertEqual(modeChanged, .modeChanged(view: ViewState(interaction: .reading, surface: .source)))

        let editApplied = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"editApplied","editId":"edit-1","renderToken":"tok-123","documentRevision":3,"startLine":4,"endLine":7,"text":"new text\n"}"#.utf8))
        XCTAssertEqual(editApplied, .editApplied(
            editId: "edit-1", renderToken: "tok-123", documentRevision: 3,
            startLine: 4, endLine: 7, text: "new text\n"))

        let blockStarted = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"editBlockStarted","start":4,"end":7}"#.utf8))
        XCTAssertEqual(blockStarted, .editBlockStarted(start: 4, end: 7))

        let blockCancelled = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"editBlockCancelled"}"#.utf8))
        XCTAssertEqual(blockCancelled, .editBlockCancelled)

        let openInApp = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"requestOpenInApp"}"#.utf8))
        XCTAssertEqual(openInApp, .requestOpenInApp)

        let log = try decoder.decode(HostMessage.self,
            from: Data(#"{"type":"log","level":"warn","message":"careful"}"#.utf8))
        XCTAssertEqual(log, .log(level: .warn, message: "careful"))
    }

    func testUnknownHostMessageTypeThrows() {
        // The v1 discriminator is gone in v2 — a stale bundle's `setMode` must throw, not
        // silently decode; so must a never-known type.
        XCTAssertThrowsError(try JSONDecoder().decode(
            HostMessage.self, from: Data(#"{"type":"setMode","mode":"source"}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(
            HostMessage.self, from: Data(#"{"type":"bogus"}"#.utf8)))
    }

    // MARK: - Golden JSON cross-check

    // Canonical wire payloads — exactly as the JS bundle emits them — decoded AND
    // re-encoded in Swift, asserting the JSON key set matches the TS contract. The
    // expected key sets below mirror host-contract.ts and the manifest emitted by
    // scripts/gen-contract.mjs (apple/contract-fields.generated.json); if the TS shape
    // changes, the generator's drift guard fails first, then these fixtures.

    private enum Golden {
        static let renderRequestKeys: Set<String> = [
            "schemaVersion", "markdown", "preRendered", "inputTruncated", "view", "capabilities",
            "documentRevision", "appearance", "flavorProfile", "theme", "settings", "mermaidTheme",
            "renderToken", "assetMap",
        ]
        static let renderResultKeys: Set<String> = [
            "html", "sourceHtml", "needsMermaid", "mermaidTheme", "properties", "stats", "assetRefs",
        ]
        static let renderStatsKeys: Set<String> = [
            "renderMs", "bytes", "truncated", "mathCount", "mermaidCount",
        ]
        static let viewStateKeys: Set<String> = ["interaction", "surface"]
        static let capabilitiesKeys: Set<String> = ["editing", "export", "webToolbar"]
        static let flavorProfileKeys: Set<String> = ["gfm", "obsidian", "math", "mermaid", "preset"]
        static let themeKeys: Set<String> = ["id", "customCss"]
        static let settingsKeys: Set<String> = ["frontmatter", "mathDelimiters"]
        static let messageTypes: Set<String> = [
            "ready", "rendered", "error", "openURL", "modeChanged",
            "editApplied", "editBlockStarted", "editBlockCancelled", "requestOpenInApp", "log",
        ]

        /// Path A request: `markdown` present, `preRendered` explicitly null.
        static let renderRequestPathA = #"""
        {
          "schemaVersion": 2,
          "markdown": "# Hello",
          "preRendered": null,
          "inputTruncated": false,
          "view": { "interaction": "reading", "surface": "rendered" },
          "capabilities": { "editing": false, "export": false, "webToolbar": true },
          "documentRevision": 0,
          "appearance": "dark",
          "flavorProfile": { "gfm": true, "obsidian": true, "math": true, "mermaid": true, "preset": "smart-superset" },
          "theme": { "id": "github", "customCss": "" },
          "settings": { "frontmatter": "table", "mathDelimiters": ["$", "$$", "\\(", "\\[", "```math"] },
          "mermaidTheme": "dark",
          "renderToken": "tok-123",
          "assetMap": {}
        }
        """#

        /// Path B request: `markdown` omitted, `preRendered` carries a RenderResult.
        static let renderRequestPathB = #"""
        {
          "schemaVersion": 2,
          "preRendered": {
            "html": "<p>hi</p>",
            "sourceHtml": "<pre>hi</pre>",
            "needsMermaid": false,
            "mermaidTheme": "default",
            "properties": { "title": "Doc" },
            "stats": { "renderMs": 1, "bytes": 9, "truncated": false, "mathCount": 0, "mermaidCount": 0 },
            "assetRefs": []
          },
          "inputTruncated": true,
          "view": { "interaction": "reading", "surface": "source" },
          "capabilities": { "editing": false, "export": false, "webToolbar": true },
          "documentRevision": 0,
          "appearance": "light",
          "flavorProfile": { "gfm": true, "obsidian": false, "math": true, "mermaid": false, "preset": "github-like" },
          "theme": { "id": "typeset", "customCss": "body{}" },
          "settings": { "frontmatter": "raw", "mathDelimiters": ["$"] },
          "mermaidTheme": "default",
          "renderToken": "tok-b",
          "assetMap": {}
        }
        """#

        /// App document-window request: editing view, full app capabilities, live revision.
        static let renderRequestEditing = #"""
        {
          "schemaVersion": 2,
          "markdown": "# Draft",
          "preRendered": null,
          "inputTruncated": false,
          "view": { "interaction": "editing", "surface": "rendered" },
          "capabilities": { "editing": true, "export": true, "webToolbar": false },
          "documentRevision": 41,
          "appearance": "light",
          "flavorProfile": { "gfm": true, "obsidian": true, "math": true, "mermaid": true, "preset": "smart-superset" },
          "theme": { "id": "github", "customCss": "" },
          "settings": { "frontmatter": "table", "mathDelimiters": ["$", "$$"] },
          "mermaidTheme": "default",
          "renderToken": "tok-edit",
          "assetMap": {}
        }
        """#

        static let renderResult = #"""
        {
          "html": "<p>hi</p>",
          "sourceHtml": "<pre>hi</pre>",
          "needsMermaid": true,
          "mermaidTheme": "dark",
          "properties": { "title": "Doc", "tags": ["a", "b"], "draft": true, "year": 2026 },
          "stats": { "renderMs": 12.5, "bytes": 42, "truncated": false, "mathCount": 0, "mermaidCount": 1 },
          "assetRefs": ["img/diagram.png"]
        }
        """#

        /// One canonical payload per HostMessage discriminator.
        static let messages: [String] = [
            #"{"type":"ready","schemaVersion":2}"#,
            #"{"type":"rendered","height":840,"hasMermaid":true,"durationMs":12.5}"#,
            #"{"type":"error","stage":"render","message":"boom"}"#,
            #"{"type":"openURL","url":"https://example.com"}"#,
            #"{"type":"modeChanged","view":{"interaction":"reading","surface":"source"}}"#,
            #"{"type":"editApplied","editId":"e-1","renderToken":"tok-123","documentRevision":1,"startLine":0,"endLine":2,"text":"x"}"#,
            #"{"type":"editBlockStarted","start":0,"end":2}"#,
            #"{"type":"editBlockCancelled"}"#,
            #"{"type":"requestOpenInApp"}"#,
            #"{"type":"log","level":"warn","message":"careful"}"#,
        ]
    }

    func testGoldenRenderRequestPathADecodeReEncodeKeyParity() throws {
        let decoded = try JSONDecoder().decode(RenderRequest.self, from: Data(Golden.renderRequestPathA.utf8))
        let object = try encodeToJSONObject(decoded)

        XCTAssertEqual(Set(object.keys), Golden.renderRequestKeys)
        XCTAssertTrue(object["preRendered"] is NSNull)          // null on Path A
        XCTAssertEqual(object["markdown"] as? String, "# Hello")
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)

        let view = try XCTUnwrap(object["view"] as? [String: Any])
        XCTAssertEqual(Set(view.keys), Golden.viewStateKeys)
        let capabilities = try XCTUnwrap(object["capabilities"] as? [String: Any])
        XCTAssertEqual(Set(capabilities.keys), Golden.capabilitiesKeys)
        let flavor = try XCTUnwrap(object["flavorProfile"] as? [String: Any])
        XCTAssertEqual(Set(flavor.keys), Golden.flavorProfileKeys)
        let theme = try XCTUnwrap(object["theme"] as? [String: Any])
        XCTAssertEqual(Set(theme.keys), Golden.themeKeys)
        let settings = try XCTUnwrap(object["settings"] as? [String: Any])
        XCTAssertEqual(Set(settings.keys), Golden.settingsKeys)
    }

    func testGoldenRenderRequestPathBDecodeReEncodeKeyParity() throws {
        let decoded = try JSONDecoder().decode(RenderRequest.self, from: Data(Golden.renderRequestPathB.utf8))
        let object = try encodeToJSONObject(decoded)

        // Path B: `markdown` omitted; every other contract key present.
        XCTAssertEqual(Set(object.keys), Golden.renderRequestKeys.subtracting(["markdown"]))
        let pre = try XCTUnwrap(object["preRendered"] as? [String: Any])
        XCTAssertEqual(Set(pre.keys), Golden.renderResultKeys)
        XCTAssertEqual(Set((try XCTUnwrap(pre["stats"] as? [String: Any])).keys), Golden.renderStatsKeys)
        // The host truncation signal round-trips.
        XCTAssertTrue(decoded.inputTruncated)
        XCTAssertEqual(object["inputTruncated"] as? Bool, true)
    }

    func testGoldenEditingRequestDecodesWithFullViewAndCapabilities() throws {
        let decoded = try JSONDecoder().decode(RenderRequest.self, from: Data(Golden.renderRequestEditing.utf8))
        XCTAssertEqual(decoded.view, ViewState(interaction: .editing, surface: .rendered))
        XCTAssertEqual(decoded.capabilities, HostCapabilities(editing: true, export: true, webToolbar: false))
        XCTAssertEqual(decoded.documentRevision, 41)

        let object = try encodeToJSONObject(decoded)
        XCTAssertEqual(Set(object.keys), Golden.renderRequestKeys)
        XCTAssertEqual(object["documentRevision"] as? Int, 41)
    }

    func testGoldenRenderResultDecodeReEncodeKeyParity() throws {
        let decoded = try JSONDecoder().decode(RenderResult.self, from: Data(Golden.renderResult.utf8))
        let object = try encodeToJSONObject(decoded)

        XCTAssertEqual(Set(object.keys), Golden.renderResultKeys)
        let stats = try XCTUnwrap(object["stats"] as? [String: Any])
        XCTAssertEqual(Set(stats.keys), Golden.renderStatsKeys)
        // Frontmatter property fidelity survives the round-trip.
        let props = try XCTUnwrap(object["properties"] as? [String: Any])
        XCTAssertEqual(props["title"] as? String, "Doc")
        XCTAssertEqual(props["tags"] as? [String], ["a", "b"])
    }

    func testGoldenHostMessageSetCoversEveryContractType() throws {
        let decoder = JSONDecoder()
        var coveredTypes: Set<String> = []

        for json in Golden.messages {
            let data = Data(json.utf8)
            // Decodes without throwing into the corresponding case…
            _ = try decoder.decode(HostMessage.self, from: data)
            // …and carries its discriminator (cross-check against the contract type set).
            let object = try XCTUnwrap(
                try JSONSerialization.jsonObject(with: data) as? [String: Any])
            coveredTypes.insert(try XCTUnwrap(object["type"] as? String))
        }

        XCTAssertEqual(coveredTypes, Golden.messageTypes)
    }

    // MARK: - Settings per-field enum fallback

    func testUnknownEnumRawFallsBackPerFieldPreservingOthers() throws {
        // A newer build wrote unknown enum raw values; only THOSE fields fall back to
        // defaults — every other valid field must survive (no wholesale reset).
        let json = #"""
        {
          "version": 2,
          "themeId": "typeset",
          "customCss": "body{}",
          "flavorPreset": "future-preset",
          "gfm": false,
          "obsidian": false,
          "math": true,
          "mermaid": false,
          "frontmatter": "totally-unknown",
          "defaultReadingSurface": "holographic",
          "defaultMode": "source",
          "mathDelimiters": ["$$"]
        }
        """#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))

        // Unknown enums degrade per-field…
        XCTAssertEqual(s.flavorPreset, Settings.defaults.flavorPreset)
        XCTAssertEqual(s.frontmatter, Settings.defaults.frontmatter)
        // …an unknown v2 surface falls back to the still-valid LEGACY key…
        XCTAssertEqual(s.defaultReadingSurface, .source)
        // …while every valid field is preserved.
        XCTAssertEqual(s.themeId, "typeset")
        XCTAssertEqual(s.customCss, "body{}")
        XCTAssertFalse(s.gfm)
        XCTAssertFalse(s.obsidian)
        XCTAssertTrue(s.math)
        XCTAssertFalse(s.mermaid)
        // The clamp normalizes: locked-on $/$$ are forced in, de-duped, first.
        XCTAssertEqual(s.mathDelimiters, ["$", "$$"])
    }
}
