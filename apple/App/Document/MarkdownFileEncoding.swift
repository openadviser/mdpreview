//
//  MarkdownFileEncoding.swift
//  mdpreview — App/Document
//
//  Lossless text-encoding detection for the editable document. The app writes
//  edits back to disk, so a lenient decode (invalid bytes → U+FFFD) would
//  permanently corrupt any file that is not UTF-8 the first time it is saved or
//  autosaved. Instead, `decode` picks an encoding whose round trip reproduces the
//  file's bytes EXACTLY, and `encode` writes the edited text back in that same
//  encoding (re-emitting the BOM when the source had one).
//
//  Policy: the document is writable only on unambiguous evidence of its encoding.
//  Heuristics may choose how a file is DISPLAYED, never that it may be saved.
//   1. A byte-order mark: UTF-32 LE/BE, UTF-8, UTF-16 LE/BE. Writable, and saves
//      keep the BOM. UTF-32 LE is tried before UTF-16 LE because its BOM
//      (FF FE 00 00) begins with the UTF-16 LE BOM; a UTF-16 LE file whose first
//      character is U+0000 fails the UTF-32 round trip and falls through to
//      UTF-16 LE. When the file also declares a DIFFERENT encoding (step 2) that
//      decodes it exactly, without U+0000 and without a leading U+FFFE:
//       - a BOM reading holding U+0000 loses to the declaration, which is then
//         writable (BOM-less UTF-16LE "\u{BBEF}\u{BF}a" is EF BB BF 00 61 00);
//       - otherwise the evidence conflicts: the BOM reading is shown, but every
//         save is refused (`refusesWrites`). EF BB BF 41 tagged UTF-16LE shows
//         UTF-8 "A", not UTF-16LE "믯䆿", and is never rewritten in either.
//   2. The encoding declared by the file's `com.apple.TextEncoding` extended
//      attribute (written by TextEdit and other Cocoa apps, and by this app's own
//      saves), when it decodes the bytes exactly without producing U+0000.
//      Writable, and honoured even when the bytes are also valid UTF-8: this app
//      declares what it writes, so BOM-less UTF-16LE "扁" (41 62) must reopen as
//      UTF-16LE, not as UTF-8 "Ab". See `usableDeclaration` for the tags skipped.
//   3. UTF-8 without a BOM and without NUL bytes (covers ASCII). Writable.
//   4. NUL-bearing data that decodes exactly, without U+0000, as BOM-less UTF-16
//      or UTF-32 (either byte order): displayed in the most plausible of those
//      readings (see `wideCandidate`), but every save is refused (`refusesWrites`).
//      NUL is valid UTF-8, so without this step a BOM-less UTF-16 LE "A\n"
//      (41 00 0A 00) would open as "A", NUL, newline, NUL. Swapping the byte order
//      of UTF-16 usually yields other valid text (一 U+4E00 reads as "N" U+004E),
//      so no reading of BOM-less wide data is trusted for writing.
//   5. Windows-1252: the common legacy encoding for Western text.
//   6. ISO Latin-1: maps every byte to one scalar, so it always round-trips. It
//      covers the five bytes Windows-1252 leaves undefined, and is the last resort
//      for malformed BOM-marked data.
//  Data reaching steps 5-6 opens read-only for saving when it holds NUL bytes (its
//  real encoding is unknown) or when, without a CR or LF byte, it also decodes as
//  NUL-free BOM-less UTF-16 / UTF-32 (see `isAmbiguousWithNULFreeWideText`).
//
//  Every candidate is verified by re-encoding, so a decoder that drops or rewrites
//  bytes (an odd-length UTF-16 body, a leading U+FEFF swallowed by Foundation) can
//  never be accepted. Every save is verified by reopening (see `encode`): the bytes
//  and the declaration the save writes must decode, through `decode` itself, to
//  canonically equivalent text in the same encoding and BOM state, still writable.
//  That rejects a legacy converter's look-alike substitution (Shift_JIS writes WAVE
//  DASH U+301C as the bytes of FULLWIDTH TILDE U+FF5E) and text whose bytes another
//  rule would claim (Windows-1252 "ï»¿A" is the UTF-8 BOM then "A"), while
//  canonically equivalent output (decomposed "e" + U+0301 written as "é") is
//  accepted.
//
//  The Quick Look extension stays on its own lenient UTF-8 decode
//  (PreviewExtension/DocumentLoader): it is read-only and reads a size-capped
//  prefix, where a strict decode would misclassify a truncated UTF-8 file.
//

import Foundation

struct MarkdownFileEncoding: Equatable {

    let encoding: String.Encoding
    /// The source started with this encoding's byte-order mark; saves re-emit it.
    let hasBOM: Bool
    /// The bytes do not identify one encoding (NUL-bearing data without a BOM or
    /// usable declaration, NUL-free data that is also wide text, or a BOM that
    /// conflicts with the declaration): the text is shown, but every `encode` throws.
    let refusesWrites: Bool

    init(encoding: String.Encoding, hasBOM: Bool, refusesWrites: Bool = false) {
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.refusesWrites = refusesWrites
    }

    /// New documents: UTF-8 without a BOM.
    static let utf8 = MarkdownFileEncoding(encoding: .utf8, hasBOM: false)

    /// User-facing encoding name, e.g. "Western (Windows Latin 1)".
    var displayName: String { String.localizedName(of: encoding) }

    /// Decodes `data` losslessly. Never fails: ISO Latin-1 accepts any bytes.
    /// `declaredEncoding` is the file's encoding metadata (see
    /// `declaredEncoding(ofFileAt:)`), ignored unless it decodes `data` exactly. A
    /// byte-order mark is tried first; a declaration that disagrees with it either
    /// wins (BOM reading holds U+0000) or makes the document read-only.
    static func decode(
        _ data: Data, declaredEncoding: String.Encoding? = nil
    ) -> (text: String, encoding: MarkdownFileEncoding) {
        let bytes = [UInt8](data)
        let declared = usableDeclaration(declaredEncoding, bytes)

        // (1) Byte-order mark, checked against a declaration that disagrees.
        if let bomReading = bomDecode(data, bytes) {
            let bomEncoding = bomReading.encoding.encoding
            // No byte-order mark is ASCII, so an ASCII declaration on a file that
            // starts with one is stale: it is not evidence for the BOM's encoding.
            let bomDeclared = declaredEncoding == .ascii ? nil : declared
            if let declared = bomDeclared, declared != bomEncoding,
               let declaredReading = cleanDecode(data, declared),
               declaredReading.text.unicodeScalars.first != "\u{FFFE}" {
                // Both readings are exact. A BOM reading holding U+0000 fails the
                // standard every declared reading must meet, while the
                // declaration's passes it: BOM-less wide text that merely starts
                // with BOM-like code units (UTF-16LE "\u{BBEF}\u{BF}a" is
                // EF BB BF 00 61 00).
                if bomReading.text.unicodeScalars.contains("\u{0}") { return declaredReading }
                // Two clean, different readings: conflicting evidence. Show the
                // BOM reading, refuse every save.
                return (bomReading.text, MarkdownFileEncoding(
                    encoding: bomEncoding, hasBOM: true, refusesWrites: true))
            }
            // A matching declaration whose reading meets the declared standard (no
            // U+0000) confirms a UTF-16/32 BOM. The UTF-8 mark is plausible by
            // accident, so a matching UTF-8 declaration is no extra evidence.
            if bomDeclared == bomEncoding, bomEncoding != .utf8,
               !bomReading.text.unicodeScalars.contains("\u{0}") {
                return bomReading
            }
            // Otherwise a BOM reading that does not look like text, of bytes that
            // another Unicode encoding also reads exactly, is ambiguous:
            // EF BB BF 00 61 00 is also UTF-16LE "\u{BBEF}\u{BF}a", and
            // FF FE 00 00 1B 00 00 00 is UTF-32LE ESC and UTF-16LE NUL ESC NUL.
            if isAmbiguousReading(bomReading.text, in: bomEncoding, data) {
                return (bomReading.text, MarkdownFileEncoding(
                    encoding: bomEncoding, hasBOM: true, refusesWrites: true))
            }
            return bomReading
        }

        // (2) Declared metadata (see `usableDeclaration`). Data that starts with a
        // byte-order mark no BOM decode accepted (FF FE 00 D8: a UTF-16LE mark and
        // an unpaired surrogate) contradicts any declaration: shown, never written.
        if let declared, let decoded = cleanDecode(data, declared) {
            guard startsWithBOMSignature(bytes) else { return decoded }
            return (decoded.text, MarkdownFileEncoding(
                encoding: declared, hasBOM: false, refusesWrites: true))
        }

        let hasNUL = bytes.contains(0)

        // (3) UTF-8.
        // A UTF-8 reading with non-text control characters, of bytes that are also
        // exact BOM-less wide text, is ambiguous: untagged UTF-16BE "明月" is
        // 66 0E 67 08, UTF-8 "f", U+000E, "g", U+0008. Shown, never written.
        if !hasNUL, let decoded = cleanDecode(data, .utf8) {
            guard isAmbiguousReading(decoded.text, in: .utf8, data) else { return decoded }
            return (decoded.text, MarkdownFileEncoding(
                encoding: .utf8, hasBOM: false, refusesWrites: true))
        }

        // (4) BOM-less UTF-16 / UTF-32: display only.
        if hasNUL, let wide = wideCandidate(bytes, data) {
            return (wide.text, MarkdownFileEncoding(
                encoding: wide.encoding.encoding, hasBOM: false, refusesWrites: true))
        }

        // (5-6) Byte-oriented fallbacks. NUL-bearing data reaching them has an
        // unknown encoding, and NUL-free data that could also be wide text is
        // ambiguous (`isAmbiguousWithNULFreeWideText`): both open read-only for
        // saving (`refusesWrites`).
        // A byte-order mark no BOM decode accepted (FF FE 0A D8) also contradicts a
        // byte-oriented reading: shown, never written.
        let refuses = hasNUL || startsWithBOMSignature(bytes)
            || isAmbiguousWithNULFreeWideText(bytes, data)
        let byteCandidates = [
            MarkdownFileEncoding(encoding: .utf8, hasBOM: false, refusesWrites: refuses),
            MarkdownFileEncoding(encoding: .windowsCP1252, hasBOM: false, refusesWrites: refuses),
        ]
        // A legacy reading holding a non-text control, of bytes that are also exact
        // wide text, is ambiguous even with a line-break byte: UTF-16BE "明語上" is
        // 66 0E 8A 9E 4E 0A, Windows-1252 "f", U+000E, "ŠžN", LF.
        func refusing(_ candidate: MarkdownFileEncoding, _ text: String) -> MarkdownFileEncoding {
            guard !candidate.refusesWrites, isAmbiguousReading(text, in: candidate.encoding, data) else {
                return candidate
            }
            return MarkdownFileEncoding(
                encoding: candidate.encoding, hasBOM: false, refusesWrites: true)
        }
        for candidate in byteCandidates {
            if let text = candidate.exactDecode(data) { return (text, refusing(candidate, text)) }
        }

        // ISO Latin-1, decoded by hand: byte N is scalar U+00NN, total and exact.
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: bytes.map { Unicode.Scalar($0) })
        let latin1Text = String(scalars)
        return (latin1Text, refusing(
            MarkdownFileEncoding(encoding: .isoLatin1, hasBOM: false, refusesWrites: refuses),
            latin1Text))
    }

    /// The first BOM-marked encoding (`bomEncodings` order) that decodes `data`
    /// exactly, BOM included.
    private static func bomDecode(
        _ data: Data, _ bytes: [UInt8]
    ) -> (text: String, encoding: MarkdownFileEncoding)? {
        for encoding in bomEncodings where bytes.starts(with: bom(for: encoding)) {
            let candidate = MarkdownFileEncoding(encoding: encoding, hasBOM: true)
            if let text = candidate.exactDecode(data) { return (text, candidate) }
        }
        return nil
    }

    /// NUL-free data that is not UTF-8 but also decodes exactly, without U+0000, as
    /// BOM-less UTF-16 (or UTF-32) cannot be told apart from wide text by its bytes:
    /// untagged UTF-16BE "日本語" (65 E5 67 2C 8A 9E) is also Windows-1252 "eåg,Šž".
    /// Real wide text has a NUL byte for every ASCII character, so NUL-free wide text
    /// has no line break; a legacy file holding a CR or LF byte is therefore taken
    /// as legacy text and stays writable. Without one, the data is ambiguous: shown
    /// in the legacy reading, never written. Accepted trade-off: a single-line,
    /// even-length legacy file with no line break (Windows-1252 "résumé") opens
    /// read-only too. Residual: NUL-free wide text whose code units contain a 0A or
    /// 0D byte (上 is U+4E0A) is still read as writable legacy text.
    private static func isAmbiguousWithNULFreeWideText(_ bytes: [UInt8], _ data: Data) -> Bool {
        guard !bytes.isEmpty, bytes.count % 2 == 0,
              !bytes.contains(0), !bytes.contains(0x0A), !bytes.contains(0x0D) else { return false }
        var encodings: [String.Encoding] = [.utf16LittleEndian, .utf16BigEndian]
        if bytes.count % 4 == 0 { encodings += [.utf32LittleEndian, .utf32BigEndian] }
        return encodings.contains { cleanDecode(data, $0) != nil }
    }

    /// Whether `text`, a reading in `chosen` that would otherwise be writable, holds
    /// a control character Markdown text does not use (U+0000, C0 other than tab,
    /// LF, FF and CR, DEL, or C1 U+0080 to U+009F) while `data` is also exact text
    /// in another Unicode encoding: UTF-8, UTF-16 LE/BE or UTF-32 LE/BE, with or
    /// without a byte-order mark. That competing reading may itself hold U+0000: a
    /// suspicious reading needs no further proof against it. Ordinary text never
    /// trips the first condition, so plain text files stay writable whatever their
    /// bytes; a file holding such controls is writable only when no other Unicode
    /// reading of its bytes exists, or when a fitting declaration names it.
    private static func isAmbiguousReading(
        _ text: String, in chosen: String.Encoding, _ data: Data
    ) -> Bool {
        let suspicious = text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0C && v != 0x0D)
                || (v >= 0x7F && v <= 0x9F)
        }
        guard suspicious, !data.isEmpty else { return false }
        let unicode: [String.Encoding] = [
            .utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian,
        ]
        return unicode.contains { encoding in
            encoding != chosen && [false, true].contains { hasBOM in
                MarkdownFileEncoding(encoding: encoding, hasBOM: hasBOM).exactDecode(data) != nil
            }
        }
    }

    /// The declared encoding `decode` should try, or nil to rely on detection.
    ///  - Byte-order-neutral UTF-16 / UTF-32: skipped, they do not say which byte
    ///    order a BOM-less file uses.
    ///  - ASCII (e.g. "us-ascii;1536", written by Foundation's ASCII writers): read as
    ///    UTF-8 when every byte is ASCII; otherwise the tag is stale and ignored. ASCII is a subset of UTF-8, so the tag adds nothing, and keeping
    ///    ASCII would make every later non-ASCII edit unsaveable.
    ///  - Everything else, byte-order-specific UTF-16 / UTF-32 included, is tried as
    ///    declared; `decode` still requires an exact, U+0000-free round trip.
    private static func usableDeclaration(
        _ declared: String.Encoding?, _ bytes: [UInt8]
    ) -> String.Encoding? {
        guard let declared, declared != .utf16, declared != .utf32 else { return nil }
        guard declared == .ascii else { return declared }
        // A stale ASCII tag on non-ASCII bytes is no evidence: use detection.
        return bytes.allSatisfy { $0 < 0x80 } ? .utf8 : nil
    }

    /// `data` decoded in this encoding when re-encoding reproduces it byte for byte.
    private func exactDecode(_ data: Data) -> String? {
        let body = data.dropFirst(bomBytes.count)
        guard let text = String(data: body, encoding: encoding),
              (try? encodeBytes(text)) == data else { return nil }
        return text
    }

    /// `data` decoded exactly in BOM-less `encoding`, provided it holds no U+0000.
    private static func cleanDecode(
        _ data: Data, _ encoding: String.Encoding
    ) -> (text: String, encoding: MarkdownFileEncoding)? {
        let candidate = MarkdownFileEncoding(encoding: encoding, hasBOM: false)
        guard let text = candidate.exactDecode(data),
              !text.unicodeScalars.contains("\u{0}") else { return nil }
        return (text, candidate)
    }

    // MARK: - BOM-less UTF-32 / UTF-16 (display only)

    /// The most plausible BOM-less wide reading of NUL-bearing data, for DISPLAY;
    /// `decode` marks it `refusesWrites`. Candidates are UTF-32 LE/BE and UTF-16
    /// LE/BE, each kept only if the data divides into whole code units and decodes
    /// and re-encodes to exactly the same bytes with no U+0000. UTF-32 validity is
    /// strict (every unit at most U+10FFFF, no surrogates), so an emoji-heavy UTF-32
    /// file is still recognised.
    ///
    /// Among several candidates, the text's own evidence orders them (see
    /// `WideEvidence`): strictly more whitespace wins, then strictly fewer
    /// implausible scalars, then the earlier of UTF-32 LE, UTF-32 BE, UTF-16 LE,
    /// UTF-16 BE.
    ///
    /// A lone UTF-16 candidate with no whitespace and no wide NUL layout
    /// (`hasWideNULPattern`) is more likely binary with stray NULs: it is left to
    /// the byte-oriented decoders, which also open it read-only. A lone UTF-32
    /// candidate is kept: the other UTF-32 order is invalid and every UTF-16
    /// reading is invalid or holds U+0000, so it is the only exact text reading
    /// ("😀😀!" has no whitespace and only one BMP scalar).
    private static func wideCandidate(
        _ bytes: [UInt8], _ data: Data
    ) -> (text: String, encoding: MarkdownFileEncoding)? {
        guard !bytes.isEmpty else { return nil }
        var encodings: [String.Encoding] = []
        if bytes.count % 4 == 0 { encodings += [.utf32LittleEndian, .utf32BigEndian] }
        if bytes.count % 2 == 0 { encodings += [.utf16LittleEndian, .utf16BigEndian] }
        let candidates = encodings.compactMap { encoding in
            cleanDecode(data, encoding).map { ($0, WideEvidence($0.text)) }
        }

        guard var best = candidates.first else { return nil }
        for candidate in candidates.dropFirst() where candidate.1.isBetter(than: best.1) {
            best = candidate
        }
        let encoding = best.0.encoding.encoding
        if candidates.count == 1, best.1.whitespace == 0,
           encoding != .utf32LittleEndian, encoding != .utf32BigEndian,
           !hasWideNULPattern(bytes, encoding: encoding) {
            return nil
        }
        return best.0
    }

    /// Plausibility evidence for one wide reading (see `wideCandidate`). Read in the
    /// wrong byte order, tab, LF, CR and space become U+0900, U+0A00, U+0D00 and
    /// U+2000, which ordinary text almost never contains, while nearly every text
    /// file has line breaks or spaces. Printable-ASCII counts are deliberately not
    /// evidence: CJK read in the wrong UTF-16 order often becomes ASCII.
    struct WideEvidence: Equatable {
        /// Tab, LF, CR and space.
        let whitespace: Int
        /// Unassigned, private-use, noncharacter, or control (other than tab, LF,
        /// CR, form feed) scalars.
        let implausible: Int

        init(_ text: String) {
            var whitespace = 0
            var implausible = 0
            for scalar in text.unicodeScalars {
                switch scalar.value {
                case 0x09, 0x0A, 0x0D, 0x20:
                    whitespace += 1
                    continue
                case 0x0C:
                    continue
                default:
                    break
                }
                let properties = scalar.properties
                switch properties.generalCategory {
                case .unassigned, .privateUse, .control, .surrogate:
                    implausible += 1
                default:
                    if properties.isNoncharacterCodePoint { implausible += 1 }
                }
            }
            self.whitespace = whitespace
            self.implausible = implausible
        }

        func isBetter(than other: WideEvidence) -> Bool {
            if whitespace != other.whitespace { return whitespace > other.whitespace }
            return implausible < other.implausible
        }
    }

    /// The NUL-placement heuristic: UTF-32 needs at least half of the units to have
    /// an all-zero high half (BMP characters); UTF-16 needs NUL bytes more often in
    /// the high-byte position than in the other, and at least a quarter of the units
    /// with a zero high byte (U+0000-U+00FF).
    private static func hasWideNULPattern(_ bytes: [UInt8], encoding: String.Encoding) -> Bool {
        let (width, highOffsets): (Int, [Int])
        switch encoding {
        case .utf32LittleEndian: (width, highOffsets) = (4, [2, 3])
        case .utf32BigEndian: (width, highOffsets) = (4, [0, 1])
        case .utf16LittleEndian: (width, highOffsets) = (2, [1])
        default: (width, highOffsets) = (2, [0])
        }
        let units = bytes.count / width
        var zeroHighUnits = 0  // every high-position byte of the unit is NUL
        var highNULs = 0       // NUL bytes in high positions
        var lowNULs = 0        // NUL bytes in the other positions
        for unit in 0..<units {
            let base = unit * width
            var allHighZero = true
            for offset in 0..<width {
                let isZero = bytes[base + offset] == 0
                if highOffsets.contains(offset) {
                    if isZero { highNULs += 1 } else { allHighZero = false }
                } else if isZero {
                    lowNULs += 1
                }
            }
            if allHighZero { zeroHighUnits += 1 }
        }
        if width == 4 { return zeroHighUnits * 2 >= units }
        return highNULs > lowNULs && zeroHighUnits * 4 >= units
    }
    // MARK: - Declared encoding metadata

    /// Name of the extended attribute Cocoa text APIs use to record a file's
    /// encoding, e.g. "utf-16le;335544576".
    static let textEncodingAttributeName = "com.apple.TextEncoding"

    /// The encoding the file at `url` declares in its `com.apple.TextEncoding`
    /// extended attribute, or nil when it has none or the value is unusable.
    static func declaredEncoding(ofFileAt url: URL) -> String.Encoding? {
        guard url.isFileURL else { return nil }
        return url.withUnsafeFileSystemRepresentation { path -> String.Encoding? in
            guard let path else { return nil }
            let size = getxattr(path, textEncodingAttributeName, nil, 0, 0, 0)
            guard size > 0, size <= 256 else { return nil }
            var buffer = [UInt8](repeating: 0, count: size)
            let read = getxattr(path, textEncodingAttributeName, &buffer, size, 0, 0)
            guard read > 0 else { return nil }
            return String(bytes: buffer.prefix(read), encoding: .utf8)
                .flatMap(encoding(fromTextEncodingAttribute:))
        }
    }

    /// Parses a `com.apple.TextEncoding` value, "<IANA charset name>;<CFStringEncoding>".
    /// The numeric CFStringEncoding is authoritative; the IANA name is the fallback
    /// when the number is missing or not an encoding this system supports.
    static func encoding(fromTextEncodingAttribute value: String) -> String.Encoding? {
        let parts = value
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{0}")))
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count > 1, let number = UInt32(parts[1]),
           let encoding = stringEncoding(fromCF: CFStringEncoding(number)) {
            return encoding
        }
        if let name = parts.first, !name.isEmpty {
            return stringEncoding(fromCF: CFStringConvertIANACharSetNameToEncoding(name as CFString))
        }
        return nil
    }

    /// The `com.apple.TextEncoding` value declaring `encoding`, e.g. "macintosh;0",
    /// or nil when the encoding has no IANA charset name.
    static func textEncodingAttributeValue(for encoding: String.Encoding) -> String? {
        let cfEncoding = CFStringConvertNSStringEncodingToEncoding(encoding.rawValue)
        guard cfEncoding != kCFStringEncodingInvalidId,
              let name = CFStringConvertEncodingToIANACharSetName(cfEncoding) as String?,
              !name.isEmpty else { return nil }
        return "\(name);\(cfEncoding)"
    }

    /// Whether a save re-declares this encoding in the `com.apple.TextEncoding`
    /// attribute (`MarkdownDocument.writeSafely`): when the bytes are not plain
    /// UTF-8, or when the source file was declared.
    func declaresOnSave(sourceDeclared: Bool) -> Bool {
        encoding != .utf8 || sourceDeclared
    }

    /// The encoding the next open will read from the declaration a save writes, or
    /// nil when the save writes none. Parsed back from the attribute value itself,
    /// exactly as `declaredEncoding(ofFileAt:)` will.
    private func declarationReadBack(sourceDeclared: Bool) -> String.Encoding? {
        guard declaresOnSave(sourceDeclared: sourceDeclared) else { return nil }
        return Self.textEncodingAttributeValue(for: encoding)
            .flatMap(Self.encoding(fromTextEncodingAttribute:))
    }

    /// Best effort: records this encoding in the `com.apple.TextEncoding` extended
    /// attribute of the file at `url`. Returns whether the attribute was written.
    @discardableResult
    func writeDeclaration(toFileAt url: URL) -> Bool {
        guard url.isFileURL, let value = Self.textEncodingAttributeValue(for: encoding) else {
            return false
        }
        let bytes = Array(value.utf8)
        return url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return setxattr(path, Self.textEncodingAttributeName, bytes, bytes.count, 0, 0) == 0
        }
    }

    /// Whether `data`, read back WITHOUT any declaration, reopens as `text` in
    /// this encoding, writable. A save whose declaration could not be recorded is
    /// safe only in that case.
    func reopensWithoutDeclaration(_ data: Data, as text: String) -> Bool {
        let reopened = Self.decode(data, declaredEncoding: nil)
        return reopened.encoding == self && reopened.text == text
    }

    /// The save failed because the file system would not store the encoding
    /// declaration the bytes need to reopen correctly.
    func declarationNotRecordedError() -> NSError {
        NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteInapplicableStringEncodingError,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "The document couldn't be saved in its original text encoding, \(displayName).",
                NSLocalizedFailureReasonErrorKey:
                    "This location can't record which text encoding the file uses, so the file "
                    + "would not open as \(displayName) again.",
                NSLocalizedRecoverySuggestionErrorKey:
                    "Save a copy to a folder on your Mac's disk. The file on disk has not been changed.",
                NSStringEncodingErrorKey: encoding.rawValue,
            ])
    }

    private static func stringEncoding(fromCF cfEncoding: CFStringEncoding) -> String.Encoding? {
        guard cfEncoding != kCFStringEncodingInvalidId, CFStringIsEncodingAvailable(cfEncoding) else {
            return nil
        }
        let raw = CFStringConvertEncodingToNSStringEncoding(cfEncoding)
        guard raw != UInt(kCFStringEncodingInvalidId) else { return nil }
        return String.Encoding(rawValue: raw)
    }

    /// Encodes `text` in this encoding (BOM included when the source had one).
    /// Throws a user-facing `NSFileWriteInapplicableStringEncodingError` when the
    /// text holds characters this encoding cannot represent, when the source's
    /// encoding could not be determined (`refusesWrites`), or when the bytes would
    /// not reopen as this text (see below). Never writes lossy bytes.
    ///
    /// Save backstop: the bytes, with the declaration the save will write
    /// (`declaresOnSave(sourceDeclared:)`), go through the same `decode` that
    /// opens documents. They are accepted only if they reopen as canonically
    /// equivalent text in this encoding, with the same BOM state, and writable.
    /// This catches every case where a save would change what the app reads back:
    /// Windows-1252 "ï»¿A" is EF BB BF 41, the UTF-8 BOM then "A"; UTF-16LE
    /// "扁", U+0000, "扁" holds NULs that no declaration explains.
    func encode(_ text: String, sourceDeclared: Bool = false) throws -> Data {
        if refusesWrites { throw undeterminedEncodingError() }
        let data = try encodeBytes(text)
        let reopened = Self.decode(
            data, declaredEncoding: declarationReadBack(sourceDeclared: sourceDeclared))
        guard reopened.encoding == self, reopened.text == text else {
            throw unrepresentableTextError()
        }
        return data
    }

    private func encodeBytes(_ text: String) throws -> Data {
        let body = encoding == .utf8
            ? Data(text.utf8)
            : text.data(using: encoding, allowLossyConversion: false)
        guard let body else { throw unrepresentableTextError() }
        // `allowLossyConversion: false` still lets some legacy converters map a
        // character to a look-alike (Shift_JIS: WAVE DASH U+301C is written as the
        // bytes of FULLWIDTH TILDE U+FF5E). Accept legacy bytes only when they
        // decode back to the text being saved. String `==` compares by canonical
        // equivalence: the converters compose decomposed input ("e" + U+0301 is
        // written as the single byte for "é"), which is the same text, while a
        // look-alike substitution is not canonically equivalent and still fails.
        if !Self.unicodeEncodings.contains(encoding) {
            guard let decoded = String(data: body, encoding: encoding), decoded == text else {
                throw unrepresentableTextError()
            }
        }
        return Data(bomBytes) + body
    }

    /// Unicode encoding forms: every scalar round-trips, so no decode-back check.
    private static let unicodeEncodings: Set<String.Encoding> = [
        .utf8, .utf16, .utf16LittleEndian, .utf16BigEndian,
        .utf32, .utf32LittleEndian, .utf32BigEndian,
    ]

    // MARK: - BOMs

    /// BOM-detectable encodings in match order (see the header note on UTF-32 LE).
    /// Whether `bytes` start with any byte-order mark `decode` recognises.
    private static func startsWithBOMSignature(_ bytes: [UInt8]) -> Bool {
        bomEncodings.contains { bytes.starts(with: bom(for: $0)) }
    }

    private static let bomEncodings: [String.Encoding] = [
        .utf32LittleEndian, .utf32BigEndian, .utf8, .utf16LittleEndian, .utf16BigEndian,
    ]

    private static func bom(for encoding: String.Encoding) -> [UInt8] {
        switch encoding {
        case .utf8: return [0xEF, 0xBB, 0xBF]
        case .utf16LittleEndian: return [0xFF, 0xFE]
        case .utf16BigEndian: return [0xFE, 0xFF]
        case .utf32LittleEndian: return [0xFF, 0xFE, 0x00, 0x00]
        case .utf32BigEndian: return [0x00, 0x00, 0xFE, 0xFF]
        default: return []
        }
    }

    private var bomBytes: [UInt8] { hasBOM ? Self.bom(for: encoding) : [] }

    // MARK: - Errors

    /// Why a `refusesWrites` document cannot be saved, shared by the save error
    /// and the window's read-only notice (`MarkdownDocument.saveRefusalExplanation`).
    private static let undeterminedEncodingReason =
        "Its bytes don't identify a single text encoding, so saving could mix text encodings in one file."
    private static let undeterminedEncodingAdvice =
        "Convert the file to UTF-8 in another app, then open it again."

    /// User-facing explanation for a document whose every save is refused
    /// (`refusesWrites`).
    static let undeterminedEncodingExplanation =
        "Changes to this document can't be saved because its text encoding couldn't be determined: "
        + "saving could mix text encodings in one file. To edit it, convert the file to UTF-8 in "
        + "another app, then open it again."

    private func undeterminedEncodingError() -> NSError {
        NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteInapplicableStringEncodingError,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "The document couldn't be saved because its text encoding couldn't be determined.",
                NSLocalizedFailureReasonErrorKey: Self.undeterminedEncodingReason,
                NSLocalizedRecoverySuggestionErrorKey:
                    Self.undeterminedEncodingAdvice + " The file on disk has not been changed.",
                NSStringEncodingErrorKey: encoding.rawValue,
            ])
    }

    private func unrepresentableTextError() -> NSError {
        NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteInapplicableStringEncodingError,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "The document couldn't be saved in its original text encoding, \(displayName).",
                NSLocalizedFailureReasonErrorKey:
                    "It contains characters that can't be saved in \(displayName) and read back unchanged.",
                NSLocalizedRecoverySuggestionErrorKey:
                    "Remove those characters and save again. The file on disk has not been changed.",
                NSStringEncodingErrorKey: encoding.rawValue,
            ])
    }
}
