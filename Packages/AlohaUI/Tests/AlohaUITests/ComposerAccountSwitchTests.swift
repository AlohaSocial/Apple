// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

/// Moving a post being written to another of the person's accounts.
@Suite("Posting from another account")
@MainActor
struct ComposerAccountSwitchTests {

    // MARK: - Mentions

    @Test("A bare mention gains the old server's domain; the rest are left alone")
    func qualifiesBareMentions() {
        let text =
            "@bob hi @carol@x.social, mail me@bob.example or see https://a.example/@dan (@eve)."
        let moved = ComposerModel.qualifyingMentions(
            in: text, fromDomain: "a.social", toDomain: "b.social")
        #expect(
            moved
                == "@bob@a.social hi @carol@x.social, mail me@bob.example or see https://a.example/@dan (@eve@a.social)."
        )
    }

    @Test("Between two accounts of one domain nothing changes")
    func sameDomainUnchanged() {
        let text = "@bob and @carol"
        #expect(
            ComposerModel.qualifyingMentions(
                in: text, fromDomain: "a.social", toDomain: "A.social") == text)
    }

    @Test("A mention at the start of a later line is qualified too")
    func qualifiesOnEveryLine() {
        let moved = ComposerModel.qualifyingMentions(
            in: "first\n@bob second", fromDomain: "a.social", toDomain: "b.social")
        #expect(moved == "first\n@bob@a.social second")
    }

    // MARK: - Moving

    @Test("The words and the person's choices move; defaults become the other account's")
    func movesWordsAndChoices() async throws {
        let (first, second) = try await makeSessions()
        let model = ComposerModel(session: first)
        await model.prepare()
        model.text = "@bob hello"
        model.visibility = .unlisted
        model.showsContentWarningField = true
        model.spoilerText = "spoilers"

        let moved = try await model.moved(to: second)

        #expect(moved.session.id == second.id)
        #expect(moved.text == "@bob@one.example hello")
        #expect(moved.visibility == .unlisted)
        #expect(moved.spoilerText == "spoilers")
        #expect(moved.showsContentWarningField)
    }

    @Test("A default that was never touched becomes the other account's default")
    func untouchedVisibilityFollowsTarget() async throws {
        let (first, second) = try await makeSessions()
        let model = ComposerModel(session: first)
        await model.prepare()
        model.text = "hello"

        let moved = try await model.moved(to: second)

        #expect(moved.visibility == second.settings.defaultVisibility)
    }

    @Test("A reply is looked up on the other server and answers that copy")
    func replyIsResolved() async throws {
        let (first, second) = try await makeSessions()
        let status = try #require(try await someStatus(first))
        let model = ComposerModel(session: first, replyTo: status)
        await model.prepare()

        let moved = try await model.moved(to: second)

        #expect(moved.replyTo?.uri == status.uri)
    }

    @Test("A reply the other server cannot find keeps the post where it was")
    func unresolvableReplyThrows() async throws {
        let (first, second) = try await makeSessions()
        var status = try #require(try await someStatus(first))
        status.uri = "https://elsewhere.example/statuses/gone"
        status.url = URL(string: "https://elsewhere.example/@x/gone")
        let model = ComposerModel(session: first, replyTo: status)
        await model.prepare()

        await #expect(throws: ComposerModel.AccountSwitchError.contextNotFound) {
            _ = try await model.moved(to: second)
        }
    }

    @Test("Uploads hold the post on its account unless they can be sent again")
    func mediaBlocksUnlessReuploadable() async throws {
        let (first, _) = try await makeSessions()
        let model = ComposerModel(session: first)
        #expect(model.accountSwitchBlock() == nil)

        model.uploader.restore([
            MediaAttachment(id: "m1", type: .image)
        ])
        #expect(model.accountSwitchBlock() == .media)
        #expect(model.accountSwitchBlock(reuploadable: ["m1"]) == nil)
    }

    @Test("Leaving after a move takes the draft saved under the old account")
    func abandonDeletesDraft() async throws {
        let (first, _) = try await makeSessions()
        let model = ComposerModel(session: first)
        model.text = "kept for a moment"
        await model.saveDraftIfNeeded()
        #expect(try await first.supportStore.drafts(accountID: first.id).count == 1)

        await model.abandonAfterMove()
        await model.saveDraftIfNeeded()

        #expect(try await first.supportStore.drafts(accountID: first.id).isEmpty)
    }
}

// MARK: - Support

/// Two accounts on two servers, answered by one mock: a post found by its
/// address on the first is found the same way from the second.
@MainActor
private func makeSessions() async throws -> (AccountSession, AccountSession) {
    let server = OneServer(MockAPIServer(configuration: .mastodon43, statusCount: 3))
    let container = StoreContainer.make(inMemory: true)
    let accounts = AccountStore(modelContainer: container)
    let timelines = TimelineStore(modelContainer: container)
    let support = SupportStore(modelContainer: container)
    var sessions: [AccountSession] = []
    for (index, host) in ["one.example", "two.example"].enumerated() {
        let base = try #require(URL(string: "https://\(host)/"))
        let snapshot = try await accounts.addAccount(
            instanceHost: host, apiBase: base,
            account: Account(id: "\(index + 1)", username: "user\(index)", acct: "user\(index)"),
            capabilities: .minimal(apiBase: base))
        sessions.append(
            AccountSession(
                snapshot: snapshot, token: "test-token", transport: server,
                timelines: timelines, support: support, accounts: accounts))
    }
    return (sessions[0], sessions[1])
}

@MainActor
private func someStatus(_ session: AccountSession) async throws -> Status? {
    try await session.client.decode(
        LossyArray<Status>.self, from: Endpoint.timelines.timeline(.home, limit: 3)
    ).elements.first
}

/// Every host answered by the one mock, which knows only its own.
private actor OneServer: HTTPTransport {
    let server: MockAPIServer
    init(_ server: MockAPIServer) { self.server = server }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let url = request.url,
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        {
            components.host = "cloud.example.test"
            request.url = components.url
        }
        return try await server.send(request)
    }
}
