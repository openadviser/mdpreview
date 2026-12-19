//
//  RichTextImportValidator.swift
//  mdpreview — App/Export
//
//  The ENFORCEABLE zero-egress boundary in front of `NSAttributedString(html:)`
//  (v1.1 plan, "Export": the importer runs unsandboxed on the main thread and its
//  import cannot be cancelled, so everything is enforced BEFORE it sees a byte):
//
//   - HARD pre-import caps: total HTML bytes, total inlined-image bytes, element
//     count, attachment (image) count — all counted cheaply on the HTML string;
//   - egress rejection: ANY fetchable non-`data:` reference (`src=` http/file/
//     mdpreview-asset, `srcset`, `<link>`, `<style>`/`url()`/`@import` in a style
//     attribute, and every other fetch-or-rescope-capable element) fails the
//     export outright — never silently stripped, because a stripped payload would
//     mean the upstream profile is broken.
//
//  `<a href="…">` hyperlinks are deliberately ALLOWED: the importer stores link
//  attributes without fetching them, and the rich-text profile preserves them by
//  design (a link is a reference, not a fetched resource).
//
//  Scan safety: the profile HTML comes from the renderer (`html:false`), which
//  entity-escapes `<` AND `"` in document text — so patterns anchored on `<tag`
//  or `attr="` can only match REAL markup, never escaped code samples.
//

import Foundation

enum RichTextImportValidator {

    struct Caps: Equatable {
        /// Total profile-HTML byte budget handed to the importer.
        var maxHTMLBytes = 8 * 1024 * 1024
        /// Summed length of every inlined `data:` image URI (mirrors the TS
        /// MAX_TOTAL_DATA_URI_BYTES budget the profile already enforced).
        var maxInlinedImageBytes = 8_000_000
        /// Element (open-tag) count — the importer's tree size driver.
        var maxElementCount = 100_000
        /// `<img>` attachment count (each becomes an NSTextAttachment).
        var maxAttachmentCount = 400

        init() {}
    }

    /// Elements that can fetch, execute, or re-scope during import. The rich-text
    /// profile emits none of them, so ANY hit is a hard reject.
    private static let forbiddenElementRegex = try! NSRegularExpression(
        pattern: "<(script|style|link|iframe|object|embed|frame|frameset|video|audio|source|track|meta|base|form|applet)\\b",
        options: [.caseInsensitive])

    /// Every `src=` attribute value, in ALL THREE quoting forms the WebKit legacy
    /// importer parses — double-quoted, single-quoted, unquoted
    /// (the old double-quote-only pattern let `src='http://…'` / `src=http://…`
    /// smuggle a fetchable ref past the gate). The unquoted branch refuses a
    /// leading `&`/quote so escaped code text (`src=&quot;…`) never false-matches;
    /// real markup from the profile is always double-quoted anyway.
    private static let srcAttrRegex = try! NSRegularExpression(
        pattern: "\\ssrc\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>\"'&][^\\s>]*))",
        options: [.caseInsensitive])

    /// `srcset` in ANY quoting form: the candidate list is fetchable regardless.
    private static let srcsetRegex = try! NSRegularExpression(
        pattern: "\\s(?:srcset|imagesrcset)\\s*=", options: [.caseInsensitive])

    /// The raster mediatypes a `data:` image src may declare — anything else
    /// (svg+xml in ANY encoding above all) is rejected: the importer hands SVG to
    /// WebKit's full parser, and non-image payloads have no business becoming
    /// NSTextAttachments. The DECLARED mediatype is only the
    /// first gate: the payload is then DECODED and sniffed via
    /// the same classifier the export inliner uses, so a disguised payload (SVG
    /// bytes declared `image/png`) can never reach the importer either. The
    /// TS-side rich-text profile keeps its own declared-mediatype check — that
    /// layer stays as-is by design; THIS boundary is the enforceable one.
    private static let rasterDataMIMEs: Set<String> = [
        "image/png", "image/jpeg", "image/gif", "image/bmp",
        "image/tiff", "image/webp", "image/heic",
    ]

    /// A style ATTRIBUTE carrying a fetchable construct (`url(`, `@import`). The
    /// profile emits no style attributes; bare `url(` in escaped code text is fine
    /// (text, not style) and is NOT matched by this attribute-anchored pattern.
    private static let styleAttrEgressRegex = try! NSRegularExpression(
        pattern: "\\sstyle\\s*=\\s*\"[^\"]*(url\\s*\\(|@import)",
        options: [.caseInsensitive])

    private static let imgTagRegex = try! NSRegularExpression(
        pattern: "<img\\b", options: [.caseInsensitive])

    /// Open tags: `<` + letter (close tags/comments/escaped text never match).
    private static let openTagRegex = try! NSRegularExpression(pattern: "<[A-Za-z]")

    /// Returns every violation (empty ⇒ the HTML may cross into the importer).
    /// One entry per violated rule, with a count where useful — the caller
    /// surfaces them verbatim in the failure alert.
    static func violations(in html: String, caps: Caps = Caps()) -> [String] {
        var found: [String] = []
        let ns = html as NSString
        let all = NSRange(location: 0, length: ns.length)

        let bytes = html.utf8.count
        if bytes > caps.maxHTMLBytes {
            found.append("document too large to convert (\(bytes) bytes; cap \(caps.maxHTMLBytes))")
        }

        let elements = openTagRegex.numberOfMatches(in: html, range: all)
        if elements > caps.maxElementCount {
            found.append("too many elements (\(elements); cap \(caps.maxElementCount))")
        }

        let attachments = imgTagRegex.numberOfMatches(in: html, range: all)
        if attachments > caps.maxAttachmentCount {
            found.append("too many embedded images (\(attachments); cap \(caps.maxAttachmentCount))")
        }

        // One pass over EVERY src attribute (double/single/unquoted forms alike):
        // non-data: refs are fetchable (hard reject); data: refs must declare a
        // raster mediatype AND carry a base64 payload whose decoded bytes SNIFF as
        // that same raster type (svg+xml/anything else/disguised payloads
        // rejected), and are byte-counted.
        var inlinedBytes = 0
        var nonDataSrcs = 0
        var badDataMIMEs: [String] = []
        for match in srcAttrRegex.matches(in: html, range: all) {
            guard let value = Self.firstCapturedGroup(of: match, in: ns) else { continue }
            if value.lowercased().hasPrefix("data:") {
                inlinedBytes += value.utf8.count
                if let problem = Self.dataMIMEViolation(inDataURI: value) {
                    badDataMIMEs.append(problem)
                }
            } else {
                nonDataSrcs += 1
            }
        }
        if inlinedBytes > caps.maxInlinedImageBytes {
            found.append("embedded images too large (\(inlinedBytes) bytes; cap \(caps.maxInlinedImageBytes))")
        }

        for match in forbiddenElementRegex.matches(in: html, range: all).prefix(3) {
            found.append("disallowed element reached the importer boundary: \(ns.substring(with: match.range))…")
        }
        if nonDataSrcs > 0 {
            found.append("non-data: resource reference reached the importer boundary (\(nonDataSrcs) src attribute(s))")
        }
        for problem in badDataMIMEs.prefix(3) {
            found.append(problem)
        }
        if srcsetRegex.firstMatch(in: html, range: all) != nil {
            found.append("srcset attribute reached the importer boundary")
        }
        if styleAttrEgressRegex.firstMatch(in: html, range: all) != nil {
            found.append("style attribute with url()/@import reached the importer boundary")
        }
        return found
    }

    /// The value of whichever quoting-form group matched (double/single/unquoted).
    private static func firstCapturedGroup(of match: NSTextCheckingResult, in ns: NSString) -> String? {
        for group in 1..<match.numberOfRanges {
            let range = match.range(at: group)
            if range.location != NSNotFound { return ns.substring(with: range) }
        }
        return nil
    }

    /// Non-nil when a `data:` src must not cross into the importer. Two gates:
    ///
    ///  1. DECLARED mediatype (the original gate — cheap, with distinct
    ///     messages): SVG is called out by name and matched loosely ("svg"
    ///     anywhere in the mediatype) so no parameter/casing spelling of
    ///     `image/svg+xml` slips past; anything off the raster allowlist rejects.
    ///  2. SNIFFED payload: the declared type is NEVER trusted —
    ///     the payload must be base64 and its DECODED leading bytes must sniff as
    ///     an allowlisted raster type, via the SAME classifier the export inliner
    ///     uses (`AssetDataURIBuilder.classifyDataURI` →
    ///     `AssetResolver.sniffImageMIME` — one sniffer, never a second copy).
    ///     A declared-vs-sniffed mismatch (GIF bytes declared `image/png`) is
    ///     rejected too: a payload that lies about its type has no business
    ///     becoming an NSTextAttachment.
    private static func dataMIMEViolation(inDataURI value: String) -> String? {
        // Gate 1 — mediatype = "data:" .. first ';' or ',' (whichever comes first).
        let afterScheme = value.dropFirst("data:".count)
        let mediatype = afterScheme
            .prefix { $0 != ";" && $0 != "," }
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        if mediatype.contains("svg") {
            return "SVG data: image reached the importer boundary"
        }
        guard rasterDataMIMEs.contains(mediatype) else {
            return "non-raster data: image reached the importer boundary (\(mediatype.isEmpty ? "no mediatype" : mediatype))"
        }
        // Gate 2 — decode + sniff (base64 required; sniffed SVG/non-raster reject).
        switch AssetDataURIBuilder.classifyDataURI(value) {
        case .reject(let reason):
            return "data: image payload failed the sniff gate at the importer boundary (\(reason))"
        case .accept(let sniffed):
            guard sniffed == mediatype else {
                return "data: image declared \(mediatype) but its payload sniffs as \(sniffed)"
            }
            return nil
        }
    }
}
