// SPDX-License-Identifier: MIT

import Testing

@testable import AlohaUI

@Suite("Suggestions are for the word at the cursor")
struct ComposerCompletionTests {
    /// The text with the cursor where `|` stands.
    private func at(_ marked: String) -> (text: String, cursor: Int) {
        let cursor = marked.firstIndex(of: "|") ?? marked.endIndex
        return (
            marked.replacing("|", with: ""),
            marked.distance(from: marked.startIndex, to: cursor)
        )
    }

    private func query(_ marked: String) -> String? {
        let (text, cursor) = at(marked)
        return ComposerCompletion.token(in: text, cursor: cursor).map { "\($0.prefix)\($0.query)" }
    }

    @Test("A handle after any white space is seen, not only after a space")
    func everyWhitespaceSplits() {
        #expect(query("Hello\n@bob|") == "@bob")
        #expect(query("Hello\t#sea|") == "#sea")
        #expect(query("Hello\u{00A0}@bob|") == "@bob")
        #expect(query("@bob|") == "@bob")
    }

    @Test("The word at the cursor counts, not the last one of the text")
    func followsCursor() {
        #expect(query("Ask @bo| about this") == "@bo")
        #expect(query("Ask @bob about| this") == nil)
        #expect(query("Ask | @bob") == nil)
        // Without a cursor, the end of the text.
        #expect(ComposerCompletion.token(in: "Ask @bob", cursor: nil)?.query == "bob")
        // One from before the text got shorter is the end as well.
        #expect(ComposerCompletion.token(in: "@bob", cursor: 40)?.query == "bob")
    }

    @Test("Ordinary words, and tokens too short to ask about, get nothing")
    func nothingToSuggest() {
        #expect(query("bob|") == nil)
        #expect(query("@b|") == nil)
        #expect(query("me@example|") == nil)
        #expect(query("|") == nil)
    }

    @Test(
        "Choosing one replaces that word and leaves the rest alone",
        arguments: [
            ("Ask @bo| about this", "Ask @bob@x.social| about this"),
            ("Hello\n@bo|", "Hello\n@bob@x.social |"),
            ("Ask @bo|, please", "Ask @bob@x.social |, please"),
            ("Thanks @bo|bby.", "Thanks @bob@x.social |."),
            ("@bo|b@y.social hi", "@bob@x.social| hi"),
            ("👩‍👩‍👧 @bo|\nnext", "👩‍👩‍👧 @bob@x.social|\nnext"),
        ])
    func replacesTheWord(before: String, after: String) {
        let (text, cursor) = at(before)
        let result = ComposerCompletion.applying("@bob@x.social", to: text, cursor: cursor)
        let expected = at(after)
        #expect(result.text == expected.text)
        // Behind the white space, whether it was there or came along.
        let written = expected.text.count > expected.cursor
        let isBeforeSpace =
            written && Array(expected.text)[expected.cursor].isWhitespace
        #expect(result.cursorOffset == expected.cursor + (isBeforeSpace ? 1 : 0))
    }
}
