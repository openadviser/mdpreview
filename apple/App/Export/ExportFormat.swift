//
//  ExportFormat.swift
//  mdpreview — App/Export
//
//  The four v1.1 export formats (plan, "Export (app-only)") and their save-panel
//  metadata. DOCX/ODT ride the NSAttributedString importer whose UTTypes are not
//  UTType constants — declared by identifier with a filename-extension fallback so
//  a missing system declaration can never disable the menu item.
//

import Foundation
import UniformTypeIdentifiers

enum ExportFormat: CaseIterable {
    case html
    case pdf
    case docx
    case odt

    var fileExtension: String {
        switch self {
        case .html: return "html"
        case .pdf: return "pdf"
        case .docx: return "docx"
        case .odt: return "odt"
        }
    }

    /// Save-panel content type. The DOCX/ODT identifiers are the canonical public
    /// UTIs; if the host has no declaration for one, fall back to a dynamic type
    /// from the extension (the panel still enforces the right suffix).
    var contentType: UTType {
        switch self {
        case .html:
            return .html
        case .pdf:
            return .pdf
        case .docx:
            return UTType("org.openxmlformats.wordprocessingml.document")
                ?? UTType(filenameExtension: "docx") ?? .data
        case .odt:
            return UTType("org.oasis-open.opendocument.text")
                ?? UTType(filenameExtension: "odt") ?? .data
        }
    }

    /// HTML and PDF export capture the live webview; DOCX/ODT render headlessly
    /// from the markdown buffer (JavaScriptCore) and never touch the webview.
    var requiresWebView: Bool {
        switch self {
        case .html, .pdf: return true
        case .docx, .odt: return false
        }
    }

    /// User-facing name for alerts/sheets.
    var displayName: String {
        switch self {
        case .html: return "HTML"
        case .pdf: return "PDF"
        case .docx: return "Word (.docx)"
        case .odt: return "OpenDocument (.odt)"
        }
    }
}
