// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation

/// Turns a status's restricted HTML into `RichText`.
///
/// `NSAttributedString`'s HTML importer is WebKit-backed and main-thread-bound,
/// which makes it unusable in a scrolling list — so this is hand-written
/// (docs/01 §3). It is `Sendable` and has no state between calls, so it runs
/// wherever the caller puts it.
public struct StatusHTMLParser: Sendable {

    /// Everything else is stripped to its text content.
    private static let supportedTags: Set<String> = [
        "p", "br", "a", "span", "strong", "b", "em", "i", "del", "s", "code", "pre",
        "blockquote", "ul", "ol", "li", "div",
    ]

    /// The most HTML read from one body. A Mastodon post is a few kilobytes;
    /// a federated one can be anything, and some callers parse on the main
    /// actor, so a body past this is cut short rather than read whole.
    static let maxInputBytes = 64 * 1024

    /// How deep formatting nests before deeper tags are read as plain text.
    /// Real posts nest a handful deep; a hostile one nests thousands.
    static let maxNesting = 32

    public init() {}

    public func parse(
        _ html: String,
        mentions: [Status.Mention] = [],
        tags: [Status.StatusTag] = [],
        emojis: [CustomEmoji] = []
    ) -> RichText {
        var builder = Builder(mentions: mentions, tags: tags, emojis: emojis)
        var tokenizer = HTMLTokenizer(Self.capped(html))

        while let token = tokenizer.next() {
            switch token {
            case .text(let text):
                builder.append(text: text)
            case .openTag(let name, let attributes, let selfClosing):
                builder.open(tag: name, attributes: attributes)
                if selfClosing { builder.close(tag: name) }
            case .closeTag(let name):
                builder.close(tag: name)
            }
        }
        return builder.finish()
    }

    /// Plain text only, for the cases that never need styling — the search
    /// index, the AI features' input, a notification body.
    public func plainText(_ html: String) -> String {
        parse(html).plainText
    }

    /// `html` cut to `maxInputBytes`, on a character boundary.
    static func capped(_ html: String) -> String {
        guard html.utf8.count > maxInputBytes else { return html }
        let cut = html.utf8.index(html.utf8.startIndex, offsetBy: maxInputBytes)
        // String subscripts round a UTF-8 index down to a character, so the
        // cut never splits one.
        return String(html[..<cut])
    }

    // MARK: - Builder

    private struct Builder {
        let mentions: [Status.Mention]
        let tags: [Status.StatusTag]
        let emojis: [CustomEmoji]

        private var runs: [RichText.Run] = []
        private var blocks: [RichText.Block] = []
        private var plain = ""

        /// Each entry is the style in force at that depth, not the one tag's
        /// own: reading the current style is then the last entry, where
        /// combining the whole stack for every run made deep nesting
        /// quadratic.
        private var styleStack: [RichText.Style] = []
        /// Tags past `maxNesting`, counted so their closing tags pop nothing.
        private var styleOverflow = 0
        private var linkStack: [RichText.Link?] = []
        /// Open `<a>`s, checked against their visible text when they close.
        private var anchors: [OpenAnchor] = []
        private var anchorOverflow = 0
        private var blockStart = 0
        private var currentBlockKind: RichText.Block.Kind = .paragraph
        private var listCounters: [Int] = []
        private var orderedStack: [Bool] = []

        init(mentions: [Status.Mention], tags: [Status.StatusTag], emojis: [CustomEmoji]) {
            self.mentions = mentions
            self.tags = tags
            self.emojis = emojis
        }

        private var currentStyle: RichText.Style { styleStack.last ?? [] }

        private var currentLink: RichText.Link? { linkStack.last.flatMap { $0 } }

        /// What a paragraph is where it stands: Mastodon writes a quote as
        /// `<blockquote><p>…</p></blockquote>`, and a paragraph inside one is
        /// still the quote.
        private var paragraphKind: RichText.Block.Kind {
            currentStyle.contains(.quote) ? .blockquote : .paragraph
        }

        mutating func append(text: String) {
            // A link's text loses every bidi control, the rest of the post
            // the overrides only (`LinkSafety.isBidiControl`).
            let text = LinkSafety.removingBidiControls(text, overridesOnly: currentLink == nil)
            guard !text.isEmpty else { return }
            // Emoji resolution happens on the text run, so a shortcode split
            // across tags is simply not an emoji — which is also true of the
            // server's own renderer.
            for piece in EmojiSplitter.split(text, emojis: emojis) {
                switch piece {
                case .text(let value):
                    guard !value.isEmpty else { continue }
                    runs.append(.init(text: value, style: currentStyle, link: currentLink))
                    plain += value
                case .emoji(let emoji):
                    runs.append(
                        .init(
                            text: ":\(emoji.shortcode):", style: currentStyle,
                            link: currentLink, emoji: emoji))
                    plain += ":\(emoji.shortcode):"
                }
            }
        }

        mutating func open(tag: String, attributes: [String: String]) {
            switch tag {
            case "br":
                runs.append(.init(text: "\n", style: currentStyle))
                plain += "\n"
            case "p", "div":
                closeBlock(paragraphKind)
            case "blockquote":
                closeBlock(.paragraph)
                pushStyle(.quote)
                currentBlockKind = .blockquote
            case "pre":
                closeBlock(.paragraph)
                pushStyle(.code)
                currentBlockKind = .codeBlock
            case "strong", "b":
                pushStyle(.bold)
            case "em", "i":
                pushStyle(.italic)
            case "del", "s":
                pushStyle(.strikethrough)
            case "code":
                pushStyle(.code)
            case "ul":
                closeBlock(.paragraph)
                orderedStack.append(false)
                listCounters.append(0)
            case "ol":
                closeBlock(.paragraph)
                orderedStack.append(true)
                listCounters.append(0)
            case "li":
                closeBlock(currentBlockKind)
                if !listCounters.isEmpty { listCounters[listCounters.count - 1] += 1 }
                currentBlockKind = .listItem(
                    ordered: orderedStack.last ?? false, index: listCounters.last ?? 1)
            case "a":
                guard anchors.count < StatusHTMLParser.maxNesting else {
                    // Too deep to check against its text, so not a link of
                    // its own: what it says is read as part of the outer one.
                    anchorOverflow += 1
                    linkStack.append(currentLink)
                    return
                }
                let link = resolveLink(attributes)
                anchors.append(OpenAnchor(link: link, firstRun: runs.count))
                linkStack.append(link)
            case "span":
                // Mastodon wraps the `@` and the domain of a mention in spans
                // with `invisible` / `ellipsis` classes. Both are presentation,
                // and the text inside them is kept — dropping the domain would
                // make two Alices look like one.
                linkStack.append(currentLink)
            default:
                break
            }
        }

        mutating func close(tag: String) {
            switch tag {
            case "p", "div":
                closeBlock(paragraphKind)
            case "blockquote", "pre":
                popStyle()
                closeBlock(currentBlockKind)
                currentBlockKind = .paragraph
            case "strong", "b", "em", "i", "del", "s", "code":
                popStyle()
            case "ul", "ol":
                if !orderedStack.isEmpty { orderedStack.removeLast() }
                if !listCounters.isEmpty { listCounters.removeLast() }
                closeBlock(currentBlockKind)
                currentBlockKind = .paragraph
            case "li":
                closeBlock(currentBlockKind)
                currentBlockKind = .paragraph
            case "a":
                if !linkStack.isEmpty { linkStack.removeLast() }
                if anchorOverflow > 0 {
                    anchorOverflow -= 1
                } else if let anchor = anchors.popLast() {
                    settle(anchor)
                }
            case "span":
                if !linkStack.isEmpty { linkStack.removeLast() }
            default:
                break
            }
        }

        private mutating func pushStyle(_ style: RichText.Style) {
            guard styleStack.count < StatusHTMLParser.maxNesting else {
                styleOverflow += 1
                return
            }
            styleStack.append(currentStyle.union(style))
        }

        private mutating func popStyle() {
            if styleOverflow > 0 {
                styleOverflow -= 1
            } else if !styleStack.isEmpty {
                styleStack.removeLast()
            }
        }

        private mutating func closeBlock(_ kind: RichText.Block.Kind) {
            guard runs.count > blockStart else {
                currentBlockKind = kind
                return
            }
            blocks.append(.init(kind: currentBlockKind, range: blockStart..<runs.count))
            blockStart = runs.count
            currentBlockKind = kind
            if !plain.hasSuffix("\n") { plain += "\n" }
        }

        /// Link classification is from the `class` attribute plus the status's
        /// own `mentions` and `tags`, which is what makes a tap route in-app.
        private func resolveLink(_ attributes: [String: String]) -> RichText.Link? {
            let href = attributes["href"] ?? ""
            let classes = Set((attributes["class"] ?? "").split(separator: " ").map(String.init))
            let url = URL(string: href)

            // Before mentions: Mastodon marks a hashtag `class="mention hashtag"`,
            // and read as a mention its `/tags/name` became a handle.
            if classes.contains("hashtag") {
                if let name = Self.tagName(fromHref: href) {
                    let canonical =
                        tags.first {
                            $0.name.caseInsensitiveCompare(name) == .orderedSame
                        }?.name ?? name
                    return .hashtag(name: canonical, url: url)
                }
            }

            if classes.contains("mention") || classes.contains("u-url") {
                // Match on the href against the mention's own URL first; fall
                // back to the handle spelled in the path.
                if let mention = mentions.first(where: { $0.url?.absoluteString == href }) {
                    return .mention(accountID: mention.id, acct: mention.acct, url: url)
                }
                if let handle = Self.handle(fromMentionHref: href),
                    let mention = mentions.first(where: {
                        $0.acct.caseInsensitiveCompare(handle) == .orderedSame
                            || $0.username.caseInsensitiveCompare(handle) == .orderedSame
                    })
                {
                    return .mention(accountID: mention.id, acct: mention.acct, url: url)
                }
                if let handle = Self.handle(fromMentionHref: href) {
                    return .mention(accountID: nil, acct: handle, url: url)
                }
            }

            guard let url else { return nil }
            return .web(url)
        }

        private static func handle(fromMentionHref href: String) -> String? {
            guard let url = URL(string: href) else { return nil }
            let components = url.pathComponents.filter { $0 != "/" }
            guard let last = components.last(where: { $0.hasPrefix("@") || !$0.isEmpty })
            else { return nil }
            let handle = last.hasPrefix("@") ? String(last.dropFirst()) : last
            guard !handle.isEmpty, let host = url.host() else {
                return handle.isEmpty ? nil : handle
            }
            return handle.contains("@") ? handle : "\(handle)@\(host)"
        }

        private static func tagName(fromHref href: String) -> String? {
            guard let url = URL(string: href) else { return nil }
            guard let last = url.pathComponents.last, !last.isEmpty, last != "/" else { return nil }
            return last.removingPercentEncoding ?? last
        }

        // MARK: - What a link shows against where it goes

        private struct OpenAnchor {
            let link: RichText.Link?
            let firstRun: Int
        }

        /// The longest stretch of a link's text read to check it: a handle or
        /// an address is short, and a bound keeps nested links linear.
        private static let visibleTextLimit = 256

        /// Checks a closed link against the text it showed. The `class`
        /// attribute is the sender's to write, so a mention whose text names
        /// somebody other than its `href` is only a web link to that `href`;
        /// and a web link whose text reads as an address on another host
        /// shows the real host after it.
        private mutating func settle(_ anchor: OpenAnchor) {
            guard let link = anchor.link, anchor.firstRun <= runs.count else { return }
            let shown = visibleText(from: anchor.firstRun)

            var settled: RichText.Link? = link
            if case .mention(_, let acct, let url) = link, !Self.text(shown, names: acct, url: url)
            {
                settled = url.map(RichText.Link.web)
                for index in anchor.firstRun..<runs.count where runs[index].link == link {
                    runs[index].link = settled
                }
            }

            guard case .web(let url) = settled, let actual = url.host(), !actual.isEmpty,
                let claimed = LinkSafety.claimedHost(in: shown),
                !LinkSafety.host(actual, matches: claimed)
            else { return }
            let disclosure = " (\(actual))"
            runs.append(.init(text: disclosure, style: currentStyle, link: settled))
            plain += disclosure
        }

        private func visibleText(from start: Int) -> String {
            var text = ""
            var count = 0
            for run in runs[start...] {
                text += run.text
                count += run.text.count
                if count >= Self.visibleTextLimit { break }
            }
            return text
        }

        /// Whether a mention's text names the account it links to: the same
        /// username and, where the text spells a server, that account's own
        /// server or the one its `href` is on. Mastodon writes `@bob`, and
        /// Misskey `@bob@host`; both pass. Anything that is not a handle
        /// fails, and so is read as the web link it really is.
        private static func text(_ shown: String, names acct: String, url: URL?) -> Bool {
            var handle = Substring(shown.trimmingCharacters(in: .whitespacesAndNewlines))
            if handle.hasPrefix("@") { handle = handle.dropFirst() }
            let parts = handle.split(separator: "@", omittingEmptySubsequences: false)
            guard (1...2).contains(parts.count), let user = parts.first, !user.isEmpty
            else { return false }

            let expected = acct.split(separator: "@", omittingEmptySubsequences: false)
            guard let expectedUser = expected.first,
                user.caseInsensitiveCompare(expectedUser) == .orderedSame
            else { return false }
            guard parts.count == 2 else { return true }

            let shownHost = parts[1]
            let hosts = [expected.count == 2 ? String(expected[1]) : nil, url?.host()]
            return hosts.contains {
                $0.map { shownHost.caseInsensitiveCompare($0) == .orderedSame } ?? false
            }
        }

        mutating func finish() -> RichText {
            // A link left open still owes its check.
            while let anchor = anchors.popLast() { settle(anchor) }
            if runs.count > blockStart {
                blocks.append(.init(kind: currentBlockKind, range: blockStart..<runs.count))
            }
            let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
            return RichText(runs: runs, plainText: trimmed, blocks: blocks)
        }
    }
}

/// Splits text around `:shortcode:` occurrences that name a known emoji.
enum EmojiSplitter {
    enum Piece: Sendable, Hashable {
        case text(String)
        case emoji(CustomEmoji)
    }

    static func split(_ text: String, emojis: [CustomEmoji]) -> [Piece] {
        guard !emojis.isEmpty, text.contains(":") else { return [.text(text)] }

        let lookup = Dictionary(
            emojis.map { ($0.shortcode, $0) }, uniquingKeysWith: { first, _ in first })
        var pieces: [Piece] = []
        var buffer = ""
        var index = text.startIndex

        while index < text.endIndex {
            guard text[index] == ":" else {
                buffer.append(text[index])
                index = text.index(after: index)
                continue
            }

            let after = text.index(after: index)
            // A shortcode is short; scanning further would make a line of prose
            // with two colons cost a linear search each time.
            let limit = text.index(after, offsetBy: 64, limitedBy: text.endIndex) ?? text.endIndex
            guard after < text.endIndex, let closing = text[after..<limit].firstIndex(of: ":")
            else {
                buffer.append(":")
                index = after
                continue
            }

            let shortcode = String(text[after..<closing])
            if let emoji = lookup[shortcode] {
                if !buffer.isEmpty {
                    pieces.append(.text(buffer))
                    buffer = ""
                }
                pieces.append(.emoji(emoji))
                index = text.index(after: closing)
            } else {
                buffer.append(":")
                index = after
            }
        }

        if !buffer.isEmpty { pieces.append(.text(buffer)) }
        return pieces.isEmpty ? [.text("")] : pieces
    }
}
