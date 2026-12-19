//
//  AppearanceResolver.swift
//  mdpreview — Shared (compiled into the app AND the Quick Look appex)
//
//  Resolves the light/dark appearance for a render WITHOUT touching `NSApp`, which is
//  unavailable in a view-based app extension (APPLICATION_EXTENSION_API_ONLY = YES).
//  The single source of truth is the hosting view's `effectiveAppearance`; the controller
//  re-resolves on `viewDidChangeEffectiveAppearance()`.
//

import AppKit

/// Pure helpers mapping an `NSAppearance` to the bridge `Appearance` enum and the
/// Swift-resolved Mermaid theme (Mermaid cannot follow `prefers-color-scheme`, so the
/// theme is decided host-side before the render — see host-contract `mermaidTheme`).
enum AppearanceResolver {

    /// Best-matches the given appearance against aqua/dark-aqua. Defaults to `.light`
    /// when the system reports something unexpected (never crashes on external state).
    static func resolve(from appearance: NSAppearance) -> Appearance {
        let match = appearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua ? .dark : .light
    }

    /// Mermaid theme name for an appearance. Mirrors the viewer's
    /// `mermaidThemeForAppearance` fallback so Path A / Path B stay consistent.
    static func mermaidTheme(for appearance: Appearance) -> String {
        appearance == .dark ? "dark" : "default"
    }
}
