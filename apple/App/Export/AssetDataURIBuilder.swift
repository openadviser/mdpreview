//
//  AssetDataURIBuilder.swift
//  mdpreview — App/Export
//
//  Re-inlines every `mdpreview-asset://` and local-relative `<img>` reference in an
//  assembled HTML export as a capped `data:` URI — the LAST transformation before
//  the standalone file is written (v1.1 plan, "Export": images pre-inlined, capped;
//  SVG never inlined; remote refs already became placeholders in the TS assembler).
//
//  Reuses the AssetResolver policy wholesale rather than re-deriving it (M2b):
//   - scope: the live window resolver's FROZEN `AssetResolver.Scope` (root + document
//     directory, realpath'd once when the preview froze them) — never re-discovered from
//     the document URL, so a later `.obsidian` marker or symlink swap cannot widen export
//     beyond what the open preview serves. `init(documentURL:)` (discovery via
//     `AssetResolver.freezeScope`) remains only for callers with no live resolver;
//   - file access via `AssetResolver.openScopedFile` + `readBounded` — the live
//     preview's descriptor primitive (no terminal symlinks, regular files only,
//     `F_GETPATH` containment against the frozen realpath, bounded read of that fd);
//   - resolution base via `AssetResolver.candidatePaths`: note-relative first, then
//     vault-relative inside a vault, each lexically confined to the scope;
//   - reference normalization via `AssetResolver.normalizeAssetRef` for asset URLs
//     and the same reject rules (absolute/`~`/empty/NUL) for bare relative refs;
//   - MIME allowlist via `AssetResolver.sniffImageMIME` (extension never trusted);
//   - the session render token is the same authority key the live preview used.
//
//  Budgets mirror the TS data-URI caps (`MAX_DATA_URI_BYTES`/`MAX_TOTAL_DATA_URI_BYTES`
//  in assets/refs.ts — 2 MB per image, 8 MB per document, measured on the emitted
//  data: URI) so the export can never inline more than the fallback render path would.
//
//  Every degraded image becomes the same styled placeholder the TS assembler emits
//  (`.mdpreview-export-placeholder`, already styled by the inlined CSS) plus one
//  warning for the post-export sheet. After this pass the output is asserted to
//  carry NO non-`data:` image reference at all.
//

import Foundation

struct AssetDataURIBuilder {

    struct Output: Equatable {
        let html: String
        let warnings: [String]
    }

    /// Frozen scope (realpath) — the same root the live render streamed assets from.
    private let scopeRootPath: String
    /// Frozen document directory (realpath) — the base relative refs resolve against first.
    private let documentDirectoryPath: String
    /// Lowercased session render token; any other token in an asset URL is rejected.
    private let renderToken: String
    /// Per-image cap on the emitted `data:` URI length (≈ bytes; base64 is ASCII).
    private let maxImageBytes: Int
    /// Per-document cap summed across every inlined `data:` URI.
    private let maxTotalImageBytes: Int

    /// Mirrors the TS `MAX_DATA_URI_BYTES` per-image cap (also enforced by the
    /// final export invariant gate — HTMLExportService.invariantViolation).
    static let defaultMaxImageBytes = 2_000_000
    /// Mirrors the TS `MAX_TOTAL_DATA_URI_BYTES` per-document budget.
    static let defaultMaxTotalImageBytes = 8_000_000

    /// The raster `data:` mediatypes an export may carry — exactly the MIMEs
    /// `AssetResolver.sniffImageMIME` can emit, minus `image/svg+xml` (scriptable;
    /// never inlined, never passed through).
    static let rasterDataURIMIMEs: Set<String> = [
        "image/png", "image/jpeg", "image/gif", "image/bmp",
        "image/tiff", "image/webp", "image/heic",
    ]

    /// Uses an already-frozen scope verbatim (the live preview resolver's `frozenScope`):
    /// nothing is re-discovered or re-resolved, so export reads exactly what the preview may.
    init(
        scope: AssetResolver.Scope,
        renderToken: String,
        maxImageBytes: Int = AssetDataURIBuilder.defaultMaxImageBytes,
        maxTotalImageBytes: Int = AssetDataURIBuilder.defaultMaxTotalImageBytes
    ) {
        self.scopeRootPath = scope.rootPath
        self.documentDirectoryPath = scope.documentDirectoryPath
        self.renderToken = renderToken.lowercased()
        self.maxImageBytes = maxImageBytes
        self.maxTotalImageBytes = maxTotalImageBytes
    }

    /// Fallback for callers with no live resolver: discovers + freezes the scope NOW with the
    /// resolver's own policy (`AssetResolver.freezeScope`).
    init(
        documentURL: URL,
        renderToken: String,
        maxImageBytes: Int = AssetDataURIBuilder.defaultMaxImageBytes,
        maxTotalImageBytes: Int = AssetDataURIBuilder.defaultMaxTotalImageBytes
    ) {
        self.init(
            scope: AssetResolver.freezeScope(for: documentURL),
            renderToken: renderToken,
            maxImageBytes: maxImageBytes,
            maxTotalImageBytes: maxTotalImageBytes)
    }

    // MARK: - Public pass

    /// Rewrites every `<img>` tag: pre-existing `data:` srcs pass through ONLY when
    /// they clear the SAME gate as freshly inlined images (raster-MIME allowlist,
    /// sniffed payload bytes, SVG rejected in any encoding, per-image + total
    /// budgets); `mdpreview-asset://` and local-relative srcs are
    /// read under the frozen scope and become capped `data:` URIs; EVERYTHING else
    /// (remote leftovers, wrong token, escapes, SVG, over-budget, unreadable)
    /// becomes a placeholder + warning. Every surviving tag has its `srcset`
    /// stripped. The output never contains a non-`data:` image reference.
    func inlineImages(in html: String) -> Output {
        var warnings: [String] = []
        var totalInlined = 0

        let result = Self.replaceImgTags(in: html) { rawTag in
            // srcset can carry non-data refs regardless of what src holds — strip
            // it from every tag that survives (placeholders replace the whole tag).
            let tag = Self.strippingSrcset(in: rawTag)
            let src = Self.attributeValue("src", in: tag).map(Self.decodeEntities) ?? ""
            let alt = Self.attributeValue("alt", in: tag).map(Self.decodeEntities) ?? ""
            let name = Self.placeholderName(src: src, alt: alt)

            func degrade(_ reason: String) -> String {
                warnings.append("\(reason): \(name)")
                return Self.placeholderElement(name: name)
            }

            if src.isEmpty { return degrade("image missing source") }
            if src.lowercased().hasPrefix("data:") {
                // Pre-existing data: URIs go through the same gate as inlined ones:
                // raster allowlist + payload sniff + the SAME byte budgets.
                if case .reject(let reason) = Self.classifyDataURI(src) {
                    return degrade(reason)
                }
                if src.utf8.count > maxImageBytes {
                    return degrade("image exceeds size limit")
                }
                if totalInlined + src.utf8.count > maxTotalImageBytes {
                    return degrade("image budget exceeded")
                }
                totalInlined += src.utf8.count
                return tag
            }

            let ref: String
            switch resolveReference(src) {
            case .reject(let reason):
                return degrade(reason)
            case .accept(let value):
                ref = value
            }

            switch readImage(ref: ref) {
            case .reject(let reason):
                return degrade(reason)
            case .accept(let dataURI):
                if dataURI.utf8.count > maxImageBytes {
                    return degrade("image exceeds size limit")
                }
                if totalInlined + dataURI.utf8.count > maxTotalImageBytes {
                    return degrade("image budget exceeded")
                }
                totalInlined += dataURI.utf8.count
                return Self.replacingSrc(in: tag, with: dataURI)
            }
        }

        return Output(html: result, warnings: warnings)
    }

    // MARK: - Pre-existing data: URI gate

    /// Classifies a pre-existing `data:` image src. Accept requires ALL of:
    ///  - a declared mediatype on the raster allowlist (SVG rejected in ANY
    ///    encoding/casing/parameter spelling — scriptable content);
    ///  - base64 payload (every real raster embed is; percent-encoded text bodies
    ///    are how SVG/HTML smuggle through);
    ///  - the DECODED leading payload bytes sniffing as an allowlisted raster type
    ///    (`AssetResolver.sniffImageMIME` — the declared type is never trusted).
    /// Byte budgets are the caller's (they need the running total).
    static func classifyDataURI(_ src: String) -> Resolution {
        guard let comma = src.firstIndex(of: ",") else {
            return .reject("image rejected (malformed data: URI)")
        }
        // "data:" is 5 chars; header = mediatype + ;parameters, case-insensitive.
        let header = src[src.index(src.startIndex, offsetBy: 5)..<comma].lowercased()
        let params = header.split(separator: ";").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let mediatype = params.first ?? ""
        if mediatype.contains("svg") { return .reject("SVG image not inlined") }
        guard rasterDataURIMIMEs.contains(mediatype) else {
            return .reject("image type not allowed")
        }
        guard params.dropFirst().contains("base64") else {
            return .reject("image type not allowed")
        }

        // Sniff the decoded payload prefix: collect the first 64 base64 alphabet
        // chars (whitespace-tolerant), truncate to a 4-char boundary, decode.
        var chars = ""
        for ch in src[src.index(after: comma)...] {
            if ch.isLetter || ch.isNumber || ch == "+" || ch == "/" {
                chars.append(ch)
                if chars.count == 64 { break }
            } else if ch == "=" {
                break
            } else if ch == " " || ch == "\n" || ch == "\r" || ch == "\t" {
                continue
            } else {
                return .reject("image rejected (malformed data: URI)")
            }
        }
        let take = (chars.count / 4) * 4
        guard take >= 4, let bytes = Data(base64Encoded: String(chars.prefix(take))) else {
            return .reject("image rejected (malformed data: URI)")
        }
        guard let sniffed = AssetResolver.sniffImageMIME(bytes) else {
            return .reject("image type not allowed")
        }
        guard sniffed != "image/svg+xml" else { return .reject("SVG image not inlined") }
        guard rasterDataURIMIMEs.contains(sniffed) else {
            return .reject("image type not allowed")
        }
        return .accept(sniffed)
    }

    // MARK: - Reference resolution

    enum Resolution: Equatable {
        case accept(String)
        case reject(String)
    }

    /// Maps the tag's src to a normalized in-scope relative ref, or a reject reason.
    private func resolveReference(_ src: String) -> Resolution {
        if let url = URL(string: src), let scheme = url.scheme?.lowercased() {
            guard scheme == AssetResolver.scheme else {
                // Remote/file/etc. — the TS assembler placeholders remote refs already;
                // anything that slipped through is degraded here (belt-and-suspenders).
                return .reject("image not exported (\(scheme):)")
            }
            guard let host = url.host?.lowercased(), host == renderToken else {
                return .reject("image rejected (render-token mismatch)")
            }
            switch AssetResolver.normalizeAssetRef(from: url) {
            case .accept(let ref): return .accept(ref)
            case .reject(let reason, _): return .reject("image rejected (\(reason))")
            }
        }
        // Bare relative ref (renderer normally rewrites these — defensive path).
        return Self.normalizeRelativeRef(src)
    }

    /// The SAME reject rules `AssetResolver.normalizeAssetRef` applies post-decode:
    /// absolute, home-relative, empty segment, NUL. Percent-decoded exactly once.
    /// `..` is confined later, against the scope, by `AssetResolver.candidatePaths`.
    static func normalizeRelativeRef(_ raw: String) -> Resolution {
        var candidate = raw
        if candidate.hasPrefix("./") { candidate = String(candidate.dropFirst(2)) }
        let decoded = candidate.removingPercentEncoding ?? candidate
        guard !decoded.isEmpty else { return .reject("image missing source") }
        guard !decoded.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return .reject("image rejected (nul-byte)")
        }
        guard !decoded.hasPrefix("/") else { return .reject("image rejected (absolute-path)") }
        guard !decoded.hasPrefix("~") else { return .reject("image rejected (home-escape)") }
        for segment in decoded.split(separator: "/", omittingEmptySubsequences: false)
        where segment.isEmpty {
            return .reject("image rejected (empty-segment)")
        }
        return .accept(decoded)
    }

    // MARK: - Scoped read → data: URI

    /// Opens the first existing in-scope candidate (note-relative, then vault-relative —
    /// the live resolver's order) through the SAME descriptor primitive as the live
    /// preview (`AssetResolver.openScopedFile`: `O_NOFOLLOW|O_NONBLOCK` open, regular-file
    /// + per-file cap preflight on the fd, `F_GETPATH` realpath re-checked against the
    /// frozen scope), then reads THAT descriptor with a bounded read (a file that grew past
    /// the cap is rejected), sniffs the MIME (allowlist; SVG is NEVER inlined — scriptable
    /// content), and returns the base64 `data:` URI. Never re-opens by path.
    private func readImage(ref: String) -> Resolution {
        let candidates: [String]
        switch AssetResolver.candidatePaths(
            forRef: ref, documentDirectory: documentDirectoryPath, scopeRoot: scopeRootPath) {
        case .reject(let reason):
            return .reject("image rejected (\(reason))")
        case .candidates(let paths):
            candidates = paths
        }
        // The per-file cap doubles as the source-byte cap: base64 expands ~4/3, so an
        // over-cap source can never fit the emitted data: URI.
        let fd: Int32
        switch AssetResolver.openScopedFile(
            candidates: candidates, scopeRoot: scopeRootPath, maxFileBytes: maxImageBytes) {
        case .opened(let openedFD, _):
            fd = openedFD
        case .reject(let reason):
            switch reason {
            case "not-found": return .reject("image not found")
            case "too-large": return .reject("image exceeds size limit")
            case "open-failed", "fstat-failed", "getpath-failed": return .reject("image unreadable")
            default: return .reject("image rejected (\(reason))")
            }
        }
        defer { close(fd) }

        let data: Data
        switch AssetResolver.readBounded(fd, maxBytes: maxImageBytes) {
        case .ok(let bytes): data = bytes
        case .tooLarge: return .reject("image exceeds size limit")
        case .ioError: return .reject("image unreadable")
        }
        guard let mime = AssetResolver.sniffImageMIME(data) else {
            return .reject("image type not allowed")
        }
        guard mime != "image/svg+xml" else { return .reject("SVG image not inlined") }
        return .accept("data:\(mime);base64,\(data.base64EncodedString())")
    }

    // MARK: - Tag surgery (renderer-emitted markup: double-quoted, entity-escaped)

    private static let imgTagRegex = try! NSRegularExpression(
        pattern: "<img\\b[^>]*>", options: [.caseInsensitive])

    /// Replace every `<img …>` tag via `transform`. `html:false` guarantees a literal
    /// `<img` can only be a real renderer/assembler-emitted tag (document text has
    /// `<` escaped), so the tag-scoped pattern cannot over-match content.
    static func replaceImgTags(in html: String, transform: (String) -> String) -> String {
        let ns = html as NSString
        var out = ""
        out.reserveCapacity(html.count)
        var cursor = 0
        for match in imgTagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            out += transform(ns.substring(with: match.range))
            cursor = match.range.location + match.range.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    /// First double-quoted `name="value"` attribute value inside a single tag.
    static func attributeValue(_ name: String, in tag: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "\\s\(name)\\s*=\\s*\"([^\"]*)\"", options: [.caseInsensitive]) else {
            return nil
        }
        let ns = tag as NSString
        guard let match = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    /// `srcset` (and the preload variant `imagesrcset`) in any quoting form —
    /// stripped ENTIRELY from every surviving tag: its candidate
    /// list can reference remote/local resources no matter what `src` holds.
    private static let srcsetAttrRegex = try! NSRegularExpression(
        pattern: "\\s(?:srcset|imagesrcset)\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s>]+)",
        options: [.caseInsensitive])

    static func strippingSrcset(in tag: String) -> String {
        let ns = tag as NSString
        return srcsetAttrRegex.stringByReplacingMatches(
            in: tag, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }

    /// Final-gate scan used by `HTMLExportService.invariantViolation`: nil when the
    /// tag is a compliant self-contained image (a `data:` src that classifies as
    /// raster and fits the per-image cap, no srcset).
    static func imageInvariantViolation(
        in tag: String,
        maxImageBytes: Int = AssetDataURIBuilder.defaultMaxImageBytes
    ) -> String? {
        guard let src = attributeValue("src", in: tag).map(decodeEntities), !src.isEmpty else {
            return "an image without a data: source survived image inlining"
        }
        guard src.lowercased().hasPrefix("data:") else {
            return "a non-data: image reference survived image inlining"
        }
        if case .reject(let reason) = classifyDataURI(src) {
            return "a non-raster data: image survived image inlining (\(reason))"
        }
        if src.utf8.count > maxImageBytes {
            return "an oversized data: image survived image inlining"
        }
        return nil
    }

    /// Swap the tag's src value for `dataURI`, preserving every other attribute.
    static func replacingSrc(in tag: String, with dataURI: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "(\\ssrc\\s*=\\s*\")[^\"]*(\")", options: [.caseInsensitive]) else {
            return tag
        }
        let ns = tag as NSString
        return regex.stringByReplacingMatches(
            in: tag,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: "$1\(NSRegularExpression.escapedTemplate(for: dataURI))$2")
    }

    /// Mirrors the TS assembler's placeholder chip (already styled by the inlined CSS).
    static func placeholderElement(name: String) -> String {
        "<span class=\"mdpreview-export-placeholder\">[image unavailable: \(escapeHTML(name))]</span>"
    }

    static func placeholderName(src: String, alt: String) -> String {
        let trimmedAlt = alt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAlt.isEmpty { return trimmedAlt }
        let basename = src.split(separator: "/").last.map(String.init) ?? ""
        return basename.isEmpty ? "unresolved" : basename
    }

    /// Undo the renderer's attribute entity-escaping (the five standard entities)
    /// so a ref like `a&amp;b.png` resolves against the real file name.
    static func decodeEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
