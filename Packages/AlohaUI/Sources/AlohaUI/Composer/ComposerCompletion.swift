// SPDX-License-Identifier: MIT

import Foundation

/// The mention or hashtag being typed, found at the cursor, and what a chosen
/// suggestion does to the text.
///
/// The composer used to look at whatever stood after the last space of the
/// whole text: a handle at the start of a new line was part of the line
/// before it, and one typed in the middle of a sentence was never seen.
nonisolated enum ComposerCompletion {
    struct Token: Equatable, Sendable {
        /// `@` or `#`.
        var prefix: Character
        /// What stands between it and the cursor.
        var query: String
        /// Where the prefix is, as a character offset.
        var start: Int
    }

    struct Result: Equatable {
        var text: String
        /// Where the cursor goes afterwards, as a character offset.
        var cursorOffset: Int
    }

    /// The token the cursor is in or at the end of; nil when the word there
    /// is an ordinary one or still too short to ask about. `cursor` is a
    /// character offset, nil for the end of the text.
    static func token(in text: String, cursor: Int?) -> Token? {
        let end = index(in: text, at: cursor)
        let start = wordStart(in: text, before: end)
        guard start < end, let first = text[start...].first, first == "@" || first == "#"
        else { return nil }
        let query = String(text[text.index(after: start)..<end])
        guard query.count >= 2 else { return nil }
        return Token(
            prefix: first, query: query,
            start: text.distance(from: text.startIndex, to: start))
    }

    /// `text` with the word at the cursor replaced by `completion` and a
    /// space after it, unless white space already follows.
    static func applying(_ completion: String, to text: String, cursor: Int?) -> Result {
        let cursor = index(in: text, at: cursor)
        let start = wordStart(in: text, before: cursor)
        let end = tokenEnd(in: text, after: cursor)
        let after = text[end...]
        let followedBySpace = after.first?.isWhitespace == true
        let before = text[..<start]
        return Result(
            text: before + completion + (followedBySpace ? "" : " ") + after,
            cursorOffset: before.count + completion.count + 1)
    }

    private static func index(in text: String, at offset: Int?) -> String.Index {
        guard let offset else { return text.endIndex }
        return text.index(text.startIndex, offsetBy: max(0, offset), limitedBy: text.endIndex)
            ?? text.endIndex
    }

    private static func wordStart(
        in text: String, before end: String.Index
    ) -> String.Index {
        text[..<end].lastIndex(where: \.isWhitespace).map { text.index(after: $0) }
            ?? text.startIndex
    }

    /// The end of the handle or tag the cursor is inside of: the letters and
    /// digits after it, and a `@`, `.` or `-` only where the name goes on
    /// behind it, so the full stop of the sentence stays.
    private static func tokenEnd(in text: String, after cursor: String.Index) -> String.Index {
        func belongs(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "_"
        }
        var end = cursor
        while end < text.endIndex {
            let next = text.index(after: end)
            if belongs(text[end]) {
                end = next
            } else if "@.-".contains(text[end]), next < text.endIndex, belongs(text[next]) {
                end = next
            } else {
                break
            }
        }
        return end
    }
}
