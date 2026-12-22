// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Synchronization
import Testing

@testable import AlohaUI

private let alice = Account(id: "a", username: "alice", acct: "alice")

/// Serialized: they all read the one failure on show (`ActionFeedback`).
@Suite("Votes, reactions and moderation of replies are shown, or taken back and said", .serialized)
@MainActor
struct StatusActionFailureTests {
    private nonisolated static let refusal = (422, #"{"error": "Nope"}"#)

    private func poll(voted: Bool = false) -> Poll {
        Poll(
            id: "p1", votesCount: voted ? 5 : 4, voted: voted, ownVotes: voted ? [1] : [],
            options: [
                .init(title: "Tea", votesCount: 2),
                .init(title: "Coffee", votesCount: voted ? 3 : 2),
            ])
    }

    private var post: Status {
        var post = Status(id: "9", account: alice)
        post.poll = poll()
        post.reactions = [Status.Reaction(name: "👍", count: 2)]
        post.replyPolicy = "everyone"
        return post
    }

    // MARK: - Votes

    @Test("A vote's result shows on every copy of the post, and in the cache")
    func voteIsShown() async throws {
        let voted = String(decoding: try JSONEncoder().encode(poll(voted: true)), as: UTF8.self)
        let session = try await makeSession { _ in (200, voted) }
        let key = PollVotes.Key(accountID: session.id, pollID: "p1")

        await StatusActions.perform(.vote(post, choices: [1]), session: session)

        #expect(!PollVotes.shared.isSending(key))
        // What a screen holding the post from before the vote draws.
        let drawn = PollVotes.shared.current(poll(), for: key)
        #expect(drawn.showsResults)
        #expect(drawn.ownVotes == [1])
        let cached = try await session.timelineStore.statuses(accountID: session.id, ids: ["9"])
        #expect(cached["9"]?.poll?.voted == true)
        // Another account on the same server has not voted.
        let other = PollVotes.Key(accountID: UUID(), pollID: "p1")
        #expect(!PollVotes.shared.current(poll(), for: other).voted)
    }

    @Test("A vote that did not go through is said, and can be sent again")
    func voteFailure() async throws {
        let session = try await makeSession { _ in Self.refusal }
        let key = PollVotes.Key(accountID: session.id, pollID: "p1")

        await StatusActions.perform(.vote(post, choices: [1]), session: session)

        #expect(ActionFeedback.shared.message?.text.hasPrefix("Your vote did not go") == true)
        #expect(!PollVotes.shared.isSending(key))
        #expect(!PollVotes.shared.current(poll(), for: key).voted)
    }

    @Test("While a vote is out, a second one is not sent")
    func oneVoteAtATime() async throws {
        let requests = Mutex(0)
        let session = try await makeSession { _ in
            requests.withLock { $0 += 1 }
            return Self.refusal
        }
        let key = PollVotes.Key(accountID: session.id, pollID: "p1")
        #expect(PollVotes.shared.begin(key))
        #expect(PollVotes.shared.isSending(key))

        await StatusActions.perform(.vote(post, choices: [1]), session: session)

        #expect(requests.withLock { $0 } == 0)
        PollVotes.shared.end(key, with: nil)
        #expect(!PollVotes.shared.isSending(key))
    }

    @Test("A newer copy of the poll wins over the vote's answer")
    func newerPollWins() {
        var later = poll(voted: true)
        later.votesCount = 40
        #expect(PollVotes.newer(of: later, and: poll(voted: true)) == later)

        var closed = poll()
        closed.expired = true
        #expect(PollVotes.newer(of: closed, and: poll(voted: true)) == closed)

        // Edited since: the options changed, and the votes were reset.
        var edited = poll()
        edited.options[0].title = "Water"
        #expect(PollVotes.newer(of: edited, and: poll(voted: true)) == edited)
    }

    // MARK: - The other actions

    @Test(
        "A refused action is said, and the post is as it was",
        arguments: ["react", "unreact", "archive", "dislike", "policy", "hide"])
    func refusedActions(_ name: String) async throws {
        let session = try await makeSession { _ in Self.refusal }
        var post = post
        if name == "unreact" { post.reactions = [Status.Reaction(name: "👍", count: 2, me: true)] }
        try await session.timelineStore.updateStatus(accountID: session.id, status: post)
        let action: StatusRowAction =
            switch name {
            case "react": .react(status: post, name: "👍", add: true)
            case "unreact": .react(status: post, name: "👍", add: false)
            case "archive": .archive(post)
            case "dislike": .dislike(post)
            case "policy": .setReplyPolicy(post, .nobody)
            default: .hideReply(post)
            }
        let before = ActionFeedback.shared.message?.id

        await StatusActions.perform(action, session: session)

        let message = try #require(ActionFeedback.shared.message)
        #expect(message.id != before)
        #expect(message.text.contains("Nope"))
        let cached = try await session.timelineStore.statuses(accountID: session.id, ids: ["9"])
        #expect(cached["9"]?.reactions == post.reactions)
        #expect(cached["9"]?.disliked == false)
        #expect(cached["9"]?.isHiddenByAuthor == false)
        #expect(cached["9"]?.replyPolicy == "everyone")
    }

    @Test("A reaction counts at once, and one that was the last goes")
    func optimisticReaction() throws {
        let added = try #require(StatusActions.reacted(to: post, with: "👍", add: true))
        #expect(added.reactions?.first?.count == 3)
        #expect(added.reactions?.first?.me == true)
        #expect(StatusActions.reacted(to: added, with: "👍", add: true) == nil)

        let new = try #require(StatusActions.reacted(to: post, with: "🎉", add: true))
        #expect(new.reactions?.map(\.name) == ["👍", "🎉"])
        let gone = try #require(StatusActions.reacted(to: new, with: "🎉", add: false))
        #expect(gone.reactions?.map(\.name) == ["👍"])
    }

    @Test("A screen's own copy follows a change, also inside a boost")
    func followsUpdates() {
        var muted = post
        muted.muted = true
        #expect(post.following(muted).muted)

        var boost = Status(id: "10", account: alice)
        boost.reblog = Box(post)
        #expect(boost.following(muted).id == "10")
        #expect(boost.following(muted).displayed.muted)
        #expect(!Status(id: "11", account: alice).following(muted).muted)
    }

    private func makeSession(
        _ script: @escaping @Sendable (String) -> (Int, String)
    ) async throws -> AccountSession {
        let container = StoreContainer.make(inMemory: true)
        let accounts = AccountStore(modelContainer: container)
        let base = try #require(URL(string: "https://cloud.example.test/"))
        let snapshot = try await accounts.addAccount(
            instanceHost: "cloud.example.test", apiBase: base,
            account: Account(id: "1", username: "reader", acct: "reader"),
            capabilities: ServerCapabilities(apiBase: base, softwareName: "nextcloud social"))
        return AccountSession(
            snapshot: snapshot, token: "test-token", transport: ScriptedTransport(script: script),
            timelines: TimelineStore(modelContainer: container),
            support: SupportStore(modelContainer: container), accounts: accounts)
    }
}

/// Answers every request from a script, given its path.
private struct ScriptedTransport: HTTPTransport {
    let script: @Sendable (String) -> (Int, String)

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let (status, body) = script(url.path())
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]))
        return (Data(body.utf8), response)
    }

    nonisolated func removeCachedResponses() {}
}
