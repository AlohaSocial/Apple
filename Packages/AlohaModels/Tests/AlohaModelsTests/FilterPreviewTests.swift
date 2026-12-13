// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaModels

@Suite("What a surface outside the lists says of a post")
struct FilterPreviewTests {
    private let account = Account(id: "1", username: "alice", acct: "alice")

    private func post(spoiler: String = "") -> Status {
        Status(id: "1", content: "<p>Words</p>", spoilerText: spoiler, account: account)
    }

    private let body: (Status) -> String = { _ in "Words" }

    @Test("A hide filter leaves nothing to say")
    func hidden() {
        #expect(FilterEvaluator.preview(of: post(), decision: .hide, body: body) == nil)
    }

    @Test("A warn filter's name stands in for the post and its warning")
    func warned() {
        let line = FilterEvaluator.preview(
            of: post(spoiler: "Spoilers"), decision: .warn(title: "Films"), body: body)
        #expect(line == FilterEvaluator.filteredLabel("Films"))
        #expect(line?.contains("Films") == true)
    }

    @Test("A content warning is said instead of the words")
    func contentWarning() {
        #expect(
            FilterEvaluator.preview(of: post(spoiler: "Spoilers"), decision: .show, body: body)
                == "Spoilers")
        #expect(FilterEvaluator.preview(of: post(), decision: .show, body: body) == "Words")
    }

    @Test("Only a keyword filter asks for the post's text")
    func textOnlyWhenNeeded() {
        let byStatus = Filter(
            id: "s", title: "This one", context: [.home], filterAction: .hide,
            statuses: [.init(id: "r", statusID: "1")])
        var asked = false
        let decision = FilterEvaluator.decision(
            for: post(), filters: [byStatus], context: .home,
            searchableText: {
                asked = true
                return ""
            })
        #expect(decision == .hide)
        #expect(!asked)
    }
}
