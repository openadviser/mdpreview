//
//  DocumentLoader.swift
//  PreviewExtension (mdpreview Quick Look appex)
//
//  Reads the previewed file's bytes safely under the Quick Look sandbox:
//   - `stat` size preflight with soft/hard ceilings (truncate over-ceiling docs with a
//     visible notice BEFORE bytes ever reach JS — §5.1/§8);
//   - read via `NSFileCoordinator` (correct iCloud / external-edit behaviour);
//   - surface an iCloud not-yet-downloaded placeholder as a recoverable error so the
//     controller can show a "downloading…" message;
//   - strip a UTF-8 BOM and decode leniently (invalid bytes → U+FFFD), never throwing on
//     malformed input.
//

import Foundation

/// The decoded document plus the metadata the controller needs to compose a render.
struct LoadedDocument {
    /// Decoded (and, if `truncated`, prefix-only) markdown text.
    var text: String
    /// Number of bytes actually decoded (post-truncation).
    var byteCount: Int
    /// True when the file exceeded the hard ceiling and only a prefix was read.
    var truncated: Bool
}

enum DocumentLoadError: Error {
    /// The file is an iCloud placeholder that isn't downloaded yet.
    case notDownloaded
    /// The bytes could not be read at all (permissions, vanished file, …).
    case unreadable(underlying: Error?)
}

enum DocumentLoader {

    /// Above this the source-view degrades to an escaped `<pre>` (the renderer handles that
    /// via `stats.truncated`); informational ceiling shared with the planner.
    static let softCapBytes = 1 * 1024 * 1024
    /// Hard ceiling — bytes beyond this are never read; the preview is truncated with a notice.
    static let hardCapBytes = 8 * 1024 * 1024

    /// Markdown prepended (visibly) to truncated documents, so the notice exists before the
    /// bytes reach the renderer. Kept as a blockquote so every theme renders it prominently.
    static let truncationNotice =
        "> **Note:** this document is large and was truncated for preview.\n\n"

    /// Loads and decodes the document at `url`, coordinating the read for correctness.
    static func load(at url: URL) throws -> LoadedDocument {
        try assertDownloaded(url)

        var coordinatorError: NSError?
        var loaded: LoadedDocument?
        var readError: Error?

        NSFileCoordinator().coordinate(
            readingItemAt: url,
            options: [.withoutChanges],
            error: &coordinatorError
        ) { coordinatedURL in
            do {
                loaded = try readBytes(at: coordinatedURL)
            } catch {
                readError = error
            }
        }

        if let coordinatorError { throw DocumentLoadError.unreadable(underlying: coordinatorError) }
        if let readError { throw readError }
        guard let loaded else { throw DocumentLoadError.unreadable(underlying: nil) }
        return loaded
    }

    // MARK: - Internals

    /// Throws `.notDownloaded` for an iCloud item whose contents aren't local yet, and best-effort
    /// kicks off a download so a retry can succeed.
    private static func assertDownloaded(_ url: URL) throws {
        guard let values = try? url.resourceValues(
            forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        ) else { return }

        guard values.isUbiquitousItem == true else { return }
        // Only a true placeholder (`.notDownloaded`) lacks local bytes. `.downloaded` (a newer
        // version exists in the cloud but the local copy is readable) and `.current` both have
        // usable bytes and must NOT fall back.
        if values.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw DocumentLoadError.notDownloaded
        }
    }

    private static func readBytes(at url: URL) throws -> LoadedDocument {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw DocumentLoadError.unreadable(underlying: error)
        }
        defer { try? handle.close() }

        var data: Data
        do {
            // HARD cap, enforced by the READ itself: always read at
            // most `hardCapBytes + 1`, never `readToEnd()`. A stale/growing file whose `stat`
            // size we cannot trust can therefore never stream unbounded bytes into the renderer.
            // The +1 sentinel lets us detect (and flag) that more bytes existed past the ceiling.
            data = try handle.read(upToCount: hardCapBytes + 1) ?? Data()
        } catch {
            throw DocumentLoadError.unreadable(underlying: error)
        }

        var truncated = false
        if data.count > hardCapBytes {
            data = data.prefix(hardCapBytes)
            truncated = true
        }

        data = stripBOM(data)

        // Lenient UTF-8: invalid byte sequences become U+FFFD rather than failing the decode.
        var text = String(decoding: data, as: UTF8.self)
        if truncated {
            text = truncationNotice + text
        }

        return LoadedDocument(text: text, byteCount: data.count, truncated: truncated)
    }

    private static func stripBOM(_ data: Data) -> Data {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        guard data.count >= bom.count else { return data }
        if Array(data.prefix(bom.count)) == bom {
            return data.subdata(in: data.startIndex.advanced(by: bom.count)..<data.endIndex)
        }
        return data
    }
}
