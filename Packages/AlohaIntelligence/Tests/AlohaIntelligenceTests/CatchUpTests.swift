// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaIntelligence

private actor Prompts {
    var all: [(instructions: String, prompt: String)] = []
    func record(_ instructions: String, _ prompt: String) { all.append((instructions, prompt)) }
}

private func status(
    _ id: String, by author: String = "alice", text: String = "Hello there",
    spoiler: String = "", visibility: Visibility = .public, sensitive: Bool = false,
    boosting: Status? = nil
) -> Status {
    Status(
        id: id, content: "<p>\(text)</p>", spoilerText: spoiler, visibility: visibility,
        sensitive: sensitive,
        account: Account(
            id: author, username: author, acct: author, displayName: author.capitalized),
        reblog: boosting.map { Box($0) })
}

@Suite("Catch-up input")
struct CatchUpSelectionTests {
    /// docs/10 §5: what a warning holds back, sensitive media and direct
    /// messages never reach the model.
    @Test("Content warnings, sensitive media and direct messages are left out")
    func exclusions() {
        let statuses = [
            status("5", text: "plain one"),
            status("4", spoiler: "spoilers", visibility: .public),
            status("3", visibility: .direct),
            status("2", sensitive: true),
            status("1", text: "plain two"),
        ]
        let items = CatchUpSelection.items(fromNewestFirst: statuses)
        #expect(items.map(\.reference) == ["1", "5"])
        #expect(items.map(\.text) == ["plain two", "plain one"])
    }

    @Test("A boost of a post behind a warning is left out too")
    func boostedWarning() {
        let hidden = status("9", by: "bob", spoiler: "cw")
        let boost = status("10", by: "carol", boosting: hidden)
        #expect(CatchUpSelection.admits(boost) == false)
        let direct = status("11", by: "bob", visibility: .direct)
        #expect(CatchUpSelection.admits(status("12", boosting: direct)) == false)
    }

    @Test("Oldest first, one entry per post, own posts and empty ones skipped")
    func orderAndDuplicates() {
        let original = status("1", by: "bob", text: "the original")
        let statuses = [
            status("4", by: "me", text: "my own"),
            status("3", by: "carol", boosting: original),
            status("2", by: "dave", text: ""),
            original,
        ]
        let items = CatchUpSelection.items(fromNewestFirst: statuses, excludingAuthorID: "me")
        #expect(items.count == 1)
        #expect(items.first?.reference == "1")
        #expect(items.first?.author == "Bob")
    }

    @Test("A long post is one capped line")
    func capped() {
        let long = String(repeating: "word ", count: 400)
        let text = CatchUpSelection.plain("line one\nline two " + long)
        #expect(!text.contains("\n"))
        #expect(text.count <= CatchUpSelection.maximumCharacters + 1)
    }
}

@Suite("Catch-up summary")
struct CatchUpSummariserTests {
    private func items(_ count: Int) -> [CatchUpItem] {
        (1...count).map {
            CatchUpItem(reference: "p\($0)", author: "A\($0 % 3)", text: "post \($0)")
        }
    }

    @Test("Points come back with the references they name, in order")
    func referencesResolve() async throws {
        let prompts = Prompts()
        let summariser = CatchUpSummariser(
            budget: 10_000, measure: { $0.count },
            respond: { instructions, prompt in
                await prompts.record(instructions, prompt)
                return "Here is what happened:\n- A1 and A2 talked [1, 2]\n- A0 posted [3]"
            })
        let digest = try await summariser.digest(items(3), kind: .timeline)
        #expect(digest.points.map(\.text) == ["A1 and A2 talked", "A0 posted"])
        #expect(digest.points.map(\.references) == [["p1", "p2"], ["p3"]])
        #expect(digest.coveredCount == 3)
        let sent = await prompts.all
        #expect(sent.count == 1)
        #expect(sent[0].instructions == CatchUpSummariser.instructions(for: .timeline))
        #expect(sent[0].prompt.hasPrefix("[1] A1: post 1"))
    }

    /// Reusing ThreadSummariser's packing: a catch-up too long for one call
    /// is done in parts, each part's numbers only pointing into that part.
    @Test("A long catch-up is summarised in parts that each stay in budget")
    func chunks() async throws {
        let prompts = Prompts()
        let summariser = CatchUpSummariser(
            budget: 40, measure: { $0.count },
            respond: { instructions, prompt in
                await prompts.record(instructions, prompt)
                // Names every number the prompt holds, and one it does not.
                let numbers = prompt.split(whereSeparator: \.isNewline).compactMap { line in
                    line.dropFirst().split(separator: "]").first.flatMap { Int($0) }
                }
                return
                    "- part \(numbers.map(String.init).joined(separator: ",")) [\(numbers.map(String.init).joined(separator: ", ")), 99]"
            })
        let digest = try await summariser.digest(items(6), kind: .timeline)
        let sent = await prompts.all
        #expect(sent.count > 1)
        #expect(sent.allSatisfy { $0.prompt.count <= 40 })
        // Every post is covered once, in order, and the made-up 99 is gone.
        #expect(digest.points.flatMap(\.references) == (1...6).map { "p\($0)" })
    }

    @Test("Past the part limit the newest posts are the ones summarised")
    func newestWhenTooMany() async throws {
        let summariser = CatchUpSummariser(
            budget: 20, measure: { $0.count },
            respond: { _, _ in "- something" })
        let digest = try await summariser.digest(items(30), kind: .activity)
        #expect(digest.points.count == CatchUpSummariser.maximumChunks)
        #expect(digest.coveredCount < 30)
    }

    @Test("Nothing to summarise is a failure")
    func empty() async {
        let summariser = CatchUpSummariser(
            budget: 100, measure: { $0.count }, respond: { _, _ in "- x" })
        await #expect(throws: IntelligenceError.failed) {
            try await summariser.digest([], kind: .timeline)
        }
    }

    @Test("Bullets in other shapes are read, preambles are not")
    func parsing() {
        let answer = """
            Sure! Here's a summary.
            1. First thing [1]
            • Second thing [2,3].
            * Third thing
            A line naming [4] without a bullet
            """
        let points = CatchUpSummariser.points(in: answer, numbers: 1...3)
        #expect(
            points.map(\.text) == [
                "First thing", "Second thing.", "Third thing", "A line naming without a bullet",
            ])
        #expect(points.map(\.numbers) == [[1], [2, 3], [], []])
    }

    @Test("An answer without bullets is one point without links")
    func prose() {
        let points = CatchUpSummariser.points(
            in: "People talked about the weather.", numbers: 1...2)
        #expect(points.count == 1)
        #expect(points[0].numbers.isEmpty)
    }

    @Test("The mock model goes through the same packing and reading")
    func mock() async throws {
        let digest = try await MockIntelligence(budget: 60)
            .catchUp(items(9), kind: .timeline)
        #expect(!digest.points.isEmpty)
        #expect(digest.points.allSatisfy { !$0.references.isEmpty })
    }

    @Test("A provider without catch-up says it is unavailable")
    func unavailableDefault() async {
        await #expect(throws: IntelligenceError.unavailable) {
            try await UnavailableIntelligence().catchUp(items(2), kind: .timeline)
        }
    }
}
