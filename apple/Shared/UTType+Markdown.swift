//
//  UTType+Markdown.swift
//  mdpreview — Shared
//
//  Canonical Markdown UTI + file-extension set (PRD FR-14). This is the single
//  Swift-side source for the identifiers that the generated Info.plist
//  `QLSupportedContentTypes`, `UTImportedTypeDeclarations`, and host-app
//  `CFBundleDocumentTypes` mirror.
//
//  Binding model (resolved per-UTI in M0): `net.daringfireball.markdown` is a
//  well-known THIRD-PARTY type — imported, never exported. `public.markdown` is
//  flagged: it may not be a registered system UTI; verified in M0 before shipping.
//  `.text` / `.txt` are deliberately NOT claimed (too broad — they would steal
//  plain text).
//

import Foundation
import UniformTypeIdentifiers

// Named `MarkdownUTI` (not `MarkdownDocument`): the latter is the app's NSDocument
// subclass per the v1.1 plan (future Info.plist `NSDocumentClass`).
enum MarkdownUTI {
    /// Well-known third-party Markdown UTI (imported, not exported).
    static let daringfireballUTI = "net.daringfireball.markdown"

    /// Flagged: may not be a registered system UTI — verify in M0 (`mdls`).
    static let publicMarkdownUTI = "public.markdown"

    /// UTIs the appex declares in `QLSupportedContentTypes` (UTI strings only).
    static let supportedUTIs = [daringfireballUTI, publicMarkdownUTI]

    /// Canonical Markdown file extensions (lowercased, no leading dot).
    /// Bound to the UTI via `UTTypeTagSpecification` -> `public.filename-extension`.
    static let fileExtensions = [
        "md", "markdown", "mdown", "mkd",
        "mdwn", "mkdn", "markdn", "mdtxt", "mdtext",
    ]

    /// True if `ext` (with or without a leading dot, any case) is a Markdown extension.
    static func isMarkdown(extension ext: String) -> Bool {
        let normalized = ext.hasPrefix(".") ? String(ext.dropFirst()) : ext
        return fileExtensions.contains(normalized.lowercased())
    }

    /// True if `url`'s path extension is a Markdown extension.
    static func isMarkdown(url: URL) -> Bool {
        isMarkdown(extension: url.pathExtension)
    }
}

extension UTType {
    /// Resolved `UTType` values for the supported Markdown UTIs (those the system
    /// can resolve at runtime). Best-effort: unresolved identifiers are dropped.
    static var markdownTypes: [UTType] {
        MarkdownUTI.supportedUTIs.compactMap { UTType($0) }
    }

    /// True if `type` conforms to (or equals) any supported Markdown UTI.
    static func isMarkdown(_ type: UTType) -> Bool {
        markdownTypes.contains { type == $0 || type.conforms(to: $0) }
    }
}
