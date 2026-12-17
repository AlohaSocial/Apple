// SPDX-License-Identifier: MIT

import AlohaHTML
import AlohaModels
import Foundation

/// One thing that happened while the reader was away: a post on Home, or an
/// activity on their account, as the words the model is given.
public struct CatchUpItem: Sendable, Hashable {
    /// What a point in the digest links back to. The caller's own key: a
    /// post's id on Home, a post's or a person's on Activities.
    public let reference: String
    public let author: String
    public let text: String

    public init(reference: String, author: String, text: String) {
        self.reference = reference
        self.author = author
        self.text = text
    }
}

/// What the items are, which is all that changes in the instructions.
public enum CatchUpKind: Sendable, Hashable {
    /// Posts on Home since the "caught up" marker.
    case timeline
    /// Activities on the reader's account since the notifications marker.
    case activity
}

/// A few short points about what was missed, in the order it happened, each
/// pointing at the items it is about (docs/10 §5).
public struct CatchUpDigest: Sendable, Hashable {
    public struct Point: Sendable, Hashable, Identifiable {
        public let id: Int
        public let text: String
        /// The items' `reference`s, in the order they came.
        public let references: [String]

        public init(id: Int, text: String, references: [String]) {
            self.id = id
            self.text = text
            self.references = references
        }
    }

    public let points: [Point]
    /// How many of the items the points were written from: the newest ones,
    /// when there were more than the device summarises at once.
    public let coveredCount: Int

    public init(points: [Point], coveredCount: Int) {
        self.points = points
        self.coveredCount = coveredCount
    }
}

/// Which posts may go into a catch-up at all (docs/10 §5).
///
/// A post behind a content warning or with sensitive media was hidden on
/// purpose, and a summary would print what the warning holds back; a
/// direct message is between its people and is never summarised. Posts with
/// no words to read (a picture alone) say nothing to the model.
public enum CatchUpSelection {
    /// The longest a single post's words may be in the input: a catch-up is
    /// about who said what, and one long post should not crowd out the rest.
    public static let maximumCharacters = 500

    /// Whether `status` may be summarised.
    public static func admits(_ status: Status) -> Bool {
        let shown = status.displayed
        guard status.visibility != .direct, shown.visibility != .direct else { return false }
        guard shown.spoilerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !shown.sensitive, !status.sensitive
        else { return false }
        return true
    }

    /// The posts as the model's items, oldest first.
    ///
    /// `statuses` are newest first, as a timeline holds them; the reader
    /// missed them in the other order, and the digest tells it that way.
    /// Nothing is reordered beyond that: there is no ranking (docs/10 §7).
    public static func items(
        fromNewestFirst statuses: [Status], excludingAuthorID ownID: String? = nil
    ) -> [CatchUpItem] {
        let parser = StatusHTMLParser()
        var seen: Set<String> = []
        var items: [CatchUpItem] = []
        for status in statuses.reversed() where admits(status) {
            let shown = status.displayed
            if let ownID, shown.account.id == ownID || status.account.id == ownID { continue }
            // The same post boosted twice is one thing that happened.
            guard seen.insert(shown.id).inserted else { continue }
            let text = plain(parser.plainText(shown.content))
            guard !text.isEmpty else { continue }
            items.append(
                CatchUpItem(reference: status.id, author: shown.account.bestDisplayName, text: text)
            )
        }
        return items
    }

    /// One line, capped: the input numbers each item on its own line.
    public static func plain(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > maximumCharacters else { return flat }
        return String(flat.prefix(maximumCharacters)) + "…"
    }
}

/// Writes a catch-up from items, in parts when they do not fit the model's
/// context, packed by `ThreadSummariser` (docs/10 §5).
///
/// Each item is numbered in the input, and the model is asked to end every
/// point with the numbers it is about. The numbers are read back and turned
/// into the items' references, and any number that was not in the part the
/// model was shown is dropped rather than linked to something it never saw.
/// The parts are summarised in order and their points kept in order: what
/// happened first is told first, and nothing is ranked.
struct CatchUpSummariser: Sendable {
    let budget: Int
    let measure: @Sendable (String) async throws -> Int
    let respond: @Sendable (_ instructions: String, _ prompt: String) async throws -> String

    /// Each part is a full model call: past this many, only the newest parts
    /// are summarised, and the digest says how many posts it covers.
    static let maximumChunks = 4
    /// A digest is a glance, not a second timeline.
    static let maximumPointsPerChunk = 3

    static func instructions(for kind: CatchUpKind) -> String {
        switch kind {
        case .timeline:
            """
            Help someone catch up on posts they missed. Each post is on its own line, \
            written as [number] author: text. Write at most three short bullet points \
            about who posted and what about, in the order the posts appear. Start each \
            bullet with "- " and end it with the numbers of the posts it is about in \
            square brackets, like [2, 5]. Neutral. Do not rank, judge or invent anything.
            """
        case .activity:
            """
            Help someone catch up on activity on their account. Each activity is on its \
            own line, written as [number] person: what happened. Write at most three \
            short bullet points about who did what, in the order the lines appear. Start \
            each bullet with "- " and end it with the numbers of the lines it is about in \
            square brackets, like [2, 5]. Neutral. Do not rank, judge or invent anything.
            """
        }
    }

    /// An item as one numbered line of the input. Numbers start at 1, as a
    /// person would count them, which is what the model answers with.
    static func line(_ item: CatchUpItem, number: Int) -> String {
        "[\(number)] \(item.author): \(CatchUpSelection.plain(item.text))"
    }

    func digest(_ items: [CatchUpItem], kind: CatchUpKind) async throws -> CatchUpDigest {
        guard !items.isEmpty else { throw IntelligenceError.failed }
        let lines = items.enumerated().map { Self.line($1, number: $0 + 1) }
        let packer = ThreadSummariser(budget: budget, measure: measure, respond: respond)
        let chunks = try await packer.packChunks(lines).suffix(Self.maximumChunks)
        let instructions = Self.instructions(for: kind)

        var points: [CatchUpDigest.Point] = []
        for chunk in chunks {
            try Task.checkCancellation()
            let answer = try await respond(instructions, chunk.text)
            let parsed = Self.points(
                in: answer, numbers: chunk.passages.lowerBound + 1...chunk.passages.upperBound)
            for (text, numbers) in parsed.prefix(Self.maximumPointsPerChunk) {
                points.append(
                    CatchUpDigest.Point(
                        id: points.count, text: text,
                        references: numbers.map { items[$0 - 1].reference }))
            }
        }
        guard !points.isEmpty else { throw IntelligenceError.failed }
        let covered = chunks.reduce(0) { $0 + $1.passages.count }
        return CatchUpDigest(points: points, coveredCount: covered)
    }

    /// The bullet points in a model's answer, each with the item numbers it
    /// ends with that are among `numbers`.
    ///
    /// Lenient about the bullet (`-`, `•`, `*`, `1.`), and about an answer
    /// that dropped the bullets but kept the numbers; a line with neither is
    /// a preamble ("Here is a summary:") and is left out. An answer with no
    /// bullet at all is still worth showing, as one point without links.
    static func points(
        in answer: String, numbers allowed: ClosedRange<Int>
    ) -> [(text: String, numbers: [Int])] {
        var found: [(String, [Int])] = []
        for raw in answer.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            let hadBullet = stripBullet(&line)
            let (text, numbers) = extractReferences(line)
            guard hadBullet || !numbers.isEmpty else { continue }
            guard !text.isEmpty else { continue }
            var kept: [Int] = []
            for number in numbers where allowed.contains(number) && !kept.contains(number) {
                kept.append(number)
            }
            found.append((text, kept))
        }
        if found.isEmpty {
            let whole = answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !whole.isEmpty { found.append((extractReferences(whole).text, [])) }
        }
        return found
    }

    /// Removes a leading bullet or list number, and says whether there was one.
    private static func stripBullet(_ line: inout String) -> Bool {
        for marker in ["- ", "• ", "* ", "– ", "— "] where line.hasPrefix(marker) {
            line = String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            return true
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        if !digits.isEmpty, digits.count <= 2 {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                line = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                return true
            }
        }
        return false
    }

    /// The numbers in every `[2, 5]` of a line, and the line without them.
    static func extractReferences(_ line: String) -> (text: String, numbers: [Int]) {
        guard let regex = try? NSRegularExpression(pattern: #"\[\s*\d+(?:\s*,\s*\d+)*\s*\]"#)
        else { return (line, []) }
        var numbers: [Int] = []
        let range = NSRange(line.startIndex..., in: line)
        for match in regex.matches(in: line, range: range) {
            guard let found = Range(match.range, in: line) else { continue }
            numbers += line[found].split { !$0.isNumber }.compactMap { Int($0) }
        }
        let stripped = regex.stringByReplacingMatches(
            in: line, range: range, withTemplate: "")
        let text = stripped.replacingOccurrences(of: "  ", with: " ")
            .replacingOccurrences(of: " .", with: ".")
            .replacingOccurrences(of: " ,", with: ",")
            .trimmingCharacters(in: .whitespaces)
        return (text, numbers)
    }
}
