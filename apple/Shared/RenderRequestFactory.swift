//
//  RenderRequestFactory.swift
//  mdpreview — Shared
//
//  The ONE place a `RenderRequest` is assembled, so the app (Live Preview, document
//  window) and the appex construct requests identically. Crucially it owns the render
//  token: `UUID().uuidString` is UPPERCASE, which fails the JS validator
//  (`/^[a-z0-9-]{16,128}$/`) AND never matches the lowercased URL host the
//  `mdpreview-asset:` scheme handler compares against — so the token is lowercased
//  here, once, for every caller.
//
//  No AppKit — compiled into the app, the appex, and the ContractTests target.
//

import Foundation

enum RenderRequestFactory {

    /// A fresh per-render authority token matching the contract's locked
    /// `^[a-z0-9-]{16,128}$` charset (lowercased UUID: 36 chars of [a-f0-9-]).
    static func makeRenderToken() -> String {
        UUID().uuidString.lowercased()
    }

    /// The locked bridge token pattern — mirrors `RENDER_TOKEN_RE` in
    /// viewer-entry.ts AND `EDIT_ID_RE` in edit/blockedit.ts (one charset/length
    /// rule for both keys). Spelled with `\A`/`\z` because ICU's `$` (unlike
    /// JavaScript's) would tolerate a trailing newline.
    static let tokenPattern = #"\A[a-z0-9-]{16,128}\z"#

    /// Shape check shared by the factory's own token tests AND the block-edit
    /// gate's `editId` validation: lowercase `[a-z0-9-]`, 16–128 chars.
    static func isValidTokenShape(_ token: String) -> Bool {
        token.range(of: tokenPattern, options: .regularExpression) != nil
    }

    /// Full v2 request. Every field is explicit except the schema version (always
    /// current), the token (fresh unless correlated by the caller) and the asset map
    /// (empty on the primary streaming path).
    static func request(
        markdown: String?,
        preRendered: RenderResult? = nil,
        inputTruncated: Bool = false,
        view: ViewState,
        capabilities: HostCapabilities,
        documentRevision: Int = 0,
        appearance: Appearance,
        flavorProfile: FlavorProfile,
        theme: ThemeSpec,
        settings: RenderSettings,
        mermaidTheme: String,
        renderToken: String = RenderRequestFactory.makeRenderToken(),
        assetMap: [String: String] = [:]
    ) -> RenderRequest {
        RenderRequest(
            schemaVersion: BridgeContract.schemaVersion,
            markdown: markdown,
            preRendered: preRendered,
            inputTruncated: inputTruncated,
            view: view,
            capabilities: capabilities,
            documentRevision: documentRevision,
            appearance: appearance,
            flavorProfile: flavorProfile,
            theme: theme,
            settings: settings,
            mermaidTheme: mermaidTheme,
            renderToken: renderToken,
            assetMap: assetMap)
    }

    /// App document-window convenience: native chrome drives the modes (webToolbar
    /// false), export granted, revision + view supplied by the window. Editing is
    /// granted only when the window says so (`editingEnabled` is false for a document
    /// whose saves are all refused; the window then never sends an editing view).
    /// Required, so no document render site can grant editing by omission.
    static func documentRequest(
        markdown: String,
        settings: Settings,
        view: ViewState,
        documentRevision: Int,
        appearance: Appearance,
        editingEnabled: Bool,
        renderToken: String = RenderRequestFactory.makeRenderToken()
    ) -> RenderRequest {
        request(
            markdown: markdown,
            view: view,
            capabilities: HostCapabilities(editing: editingEnabled, export: true, webToolbar: false),
            documentRevision: documentRevision,
            appearance: appearance,
            flavorProfile: settings.flavorProfile,
            theme: settings.themeSpec,
            settings: settings.renderSettings,
            mermaidTheme: appearance == .dark ? "dark" : "default",
            renderToken: renderToken)
    }

    /// App-embedded preview convenience (Settings Live Preview, self-test): read-only,
    /// rendered surface, no web toolbar (the panel has no chrome), revision 0.
    static func request(
        markdown: String,
        settings: Settings,
        appearance: Appearance,
        surface: Surface = .rendered
    ) -> RenderRequest {
        request(
            markdown: markdown,
            view: ViewState(interaction: .reading, surface: surface),
            capabilities: HostCapabilities(editing: false, export: false, webToolbar: false),
            appearance: appearance,
            flavorProfile: settings.flavorProfile,
            theme: settings.themeSpec,
            settings: settings.renderSettings,
            mermaidTheme: appearance == .dark ? "dark" : "default")
    }
}
