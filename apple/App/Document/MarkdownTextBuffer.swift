//
//  MarkdownTextBuffer.swift
//  mdpreview — App/Document
//
//  Pure value-type splice engine for block edits (v1.1 plan, M1b). The single place
//  that mutates the canonical markdown text by line range; `MarkdownDocument` owns one.
//
//  Line model (locked semantics, mirrors the contract's line-range conventions):
//   - Lines are maximal chunks terminated by "\n" or "\r\n"; a trailing terminator
//     closes the last line and does NOT create an extra empty line ("a\n" is 1 line,
//     "" is 0 lines). A lone "\r" is content, never a line break.
//   - Ranges are 0-based, end-exclusive [startLine, endLine); startLine == endLine
//     is an insertion (== lineCount inserts at EOF). Invalid ranges throw a typed
//     `EditError` BEFORE any mutation — this type never traps on caller input.
//   - Replacement text uses "\n" (CRLF tolerated); on commit it is converted to the
//     document's dominant line ending, detected once at init and sticky thereafter.
//     Untouched lines keep their original bytes (mixed-ending docs stay mixed).
//   - Terminator discipline: a non-empty replacement gains a trailing terminator iff
//     lines follow it, or the document previously ended with a newline, or the
//     replacement itself ends with one — so a no-final-newline document stays that
//     way when its last line is edited. A pure EOF insertion after an unterminated
//     last line first terminates that line (structural necessity).
//
//  O(n) reassembly per edit is acceptable: editing is capped well below preview sizes.
//

import Foundation

struct MarkdownTextBuffer: Equatable {

    enum LineEnding: String, Equatable {
        case lf = "\n"
        case crlf = "\r\n"
    }

    enum EditError: Error, Equatable {
        case invertedRange(startLine: Int, endLine: Int)
        case rangeOutOfBounds(startLine: Int, endLine: Int, lineCount: Int)
    }

    /// The canonical document text (original bytes preserved outside edited ranges).
    private(set) var text: String
    /// Dominant terminator detected at init (CRLF wins only a strict majority; ties → LF).
    let lineEnding: LineEnding

    private var lineContents: [String]
    private var lineTerminators: [String]  // "" only ever on the last line

    var lineCount: Int { lineContents.count }
    var endsWithNewline: Bool { lineTerminators.last.map { !$0.isEmpty } ?? false }

    init(text: String) {
        self.text = text
        let parsed = Self.parse(text)
        self.lineContents = parsed.contents
        self.lineTerminators = parsed.terminators
        self.lineEnding = Self.dominantLineEnding(of: parsed.terminators)
    }

    /// Line content without its terminator; nil when out of range (accessor never traps).
    func line(at index: Int) -> String? {
        guard index >= 0 && index < lineContents.count else { return nil }
        return lineContents[index]
    }

    /// Replaces lines [startLine, endLine) with `replacement`. Empty replacement deletes
    /// the lines (including their terminators). Validates before mutating; on throw the
    /// buffer is unchanged.
    mutating func replaceLines(from startLine: Int, to endLine: Int, with replacement: String) throws {
        guard startLine <= endLine else {
            throw EditError.invertedRange(startLine: startLine, endLine: endLine)
        }
        guard startLine >= 0, endLine <= lineCount else {
            throw EditError.rangeOutOfBounds(startLine: startLine, endLine: endLine, lineCount: lineCount)
        }

        let docEndedWithNewline = endsWithNewline
        var newContents = Array(lineContents[..<startLine])
        var newTerminators = Array(lineTerminators[..<startLine])
        let suffixContents = Array(lineContents[endLine...])
        let suffixTerminators = Array(lineTerminators[endLine...])

        if !replacement.isEmpty {
            // Pure EOF insertion after an unterminated last line: terminate it first,
            // otherwise the inserted text would join that line.
            if startLine == lineCount, let last = newTerminators.indices.last,
               newTerminators[last].isEmpty {
                newTerminators[last] = lineEnding.rawValue
            }

            let normalized = replacement.replacingOccurrences(of: "\r\n", with: "\n")
            let parsed = Self.parse(normalized)
            let replacementEndsWithNewline = parsed.terminators.last.map { !$0.isEmpty } ?? false

            for (i, content) in parsed.contents.enumerated() {
                newContents.append(content)
                if i < parsed.contents.count - 1 {
                    newTerminators.append(lineEnding.rawValue)
                } else {
                    let needsTerminator = !suffixContents.isEmpty
                        || docEndedWithNewline
                        || replacementEndsWithNewline
                    newTerminators.append(needsTerminator ? lineEnding.rawValue : "")
                }
            }
        }

        newContents += suffixContents
        newTerminators += suffixTerminators

        var assembled = ""
        for (content, terminator) in zip(newContents, newTerminators) {
            assembled += content
            assembled += terminator
        }
        text = assembled
        lineContents = newContents
        lineTerminators = newTerminators
    }

    // MARK: - Internals

    /// Splits on unicode scalars (never Characters: "\r\n" is a single grapheme and
    /// would hide bare "\n" from Character-level searches).
    private static func parse(_ text: String) -> (contents: [String], terminators: [String]) {
        var contents: [String] = []
        var terminators: [String] = []
        var current = String.UnicodeScalarView()

        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                if current.last == "\r" {
                    current.removeLast()
                    contents.append(String(current))
                    terminators.append("\r\n")
                } else {
                    contents.append(String(current))
                    terminators.append("\n")
                }
                current = String.UnicodeScalarView()
            } else {
                current.append(scalar)
            }
        }
        if !current.isEmpty {
            contents.append(String(current))
            terminators.append("")
        }
        return (contents, terminators)
    }

    private static func dominantLineEnding(of terminators: [String]) -> LineEnding {
        var lf = 0
        var crlf = 0
        for terminator in terminators {
            if terminator == "\r\n" { crlf += 1 } else if terminator == "\n" { lf += 1 }
        }
        return crlf > lf ? .crlf : .lf
    }
}
