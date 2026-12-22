// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing
import UserNotifications

@testable import AlohaUI

/// A reply typed on the lock screen used to be thrown away: the action mapped
/// to "open the composer", which nothing on a lock screen can do. These pin
/// what is sent instead.
@Suite("Notification responses")
@MainActor
struct NotificationResponderTests {
    private let author = Account(id: "a", username: "alice", acct: "alice@remote.test")

    private func status(
        visibility: Visibility = .public, spoiler: String = "", mentions: [Status.Mention] = []
    ) -> Status {
        Status(
            id: "42", spoilerText: spoiler, visibility: visibility, account: author,
            mentions: mentions)
    }

    @Test("A reply addresses the author, as the composer would")
    func replyAddsTheAuthor() {
        let text = NotificationResponder.replyText(
            typed: "Thanks!", to: status(), viewerHandle: "me")
        #expect(text == "@alice@remote.test Thanks!")
    }

    @Test("A mention the person typed themselves is not added twice")
    func typedMentionIsNotDoubled() {
        let text = NotificationResponder.replyText(
            typed: "@Alice@remote.test thanks", to: status(), viewerHandle: "me")
        #expect(text == "@Alice@remote.test thanks")
    }

    @Test("Everyone in the conversation is addressed, minus the replier")
    func replyAddressesTheConversation() {
        let mentions = [
            Status.Mention(id: "b", username: "bob", acct: "bob"),
            Status.Mention(id: "m", username: "me", acct: "me"),
        ]
        let text = NotificationResponder.replyText(
            typed: "hi", to: status(mentions: mentions), viewerHandle: "me")
        #expect(text == "@alice@remote.test @bob hi")
    }

    @Test("A reply is never less restrictive than what it answers, and keeps its warning")
    func replyDraftFollowsTheParent() {
        let draft = NotificationResponder.replyDraft(
            typed: "hi", to: status(visibility: .private, spoiler: "spoilers"),
            viewerHandle: "me", defaultVisibility: .public)
        #expect(draft.visibility == .private)
        #expect(draft.spoilerText == "spoilers")
        #expect(draft.inReplyToID == "42")
    }

    @Test("A tap opens the post, or the notifications screen when there is none")
    func tapRoute() {
        #expect(NotificationResponder.route(forTapOn: "7") == .thread(statusID: "7"))
        #expect(NotificationResponder.route(forTapOn: nil) == .notifications)
    }

    @Test("An empty status id in the payload is no status")
    func emptyStatusIDIsNone() {
        let reply = NotificationReply(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: ["accountID": UUID().uuidString, "statusID": ""], typedText: nil)
        #expect(reply.statusID == nil)
        #expect(reply.accountID != nil)
    }

    @Test("Only a mention interrupts while the app is in front")
    func foregroundPresentation() {
        #expect(NotificationResponder.presentationOptions(forCategory: "mention").contains(.banner))
        #expect(
            !NotificationResponder.presentationOptions(forCategory: "generic").contains(.banner))
        #expect(NotificationResponder.presentationOptions(forCategory: "generic").contains(.list))
        // A direct message is somebody talking to you too.
        #expect(
            NotificationResponder.presentationOptions(
                forCategory: NotificationAlert.directMessageCategory
            ).contains(.banner))
    }

    @Test("With the app's sounds on, a direct message's banner leaves the sound to the app")
    func directMessageSoundIsTheApps() {
        let direct = NotificationAlert.directMessageCategory
        #expect(
            NotificationResponder.presentationOptions(forCategory: direct, appPlaysSounds: false)
                .contains(.sound))
        let quiet = NotificationResponder.presentationOptions(
            forCategory: direct, appPlaysSounds: true)
        #expect(quiet.contains(.banner))
        #expect(!quiet.contains(.sound))
        // A mention that is not direct has no chime of the app's own.
        #expect(
            NotificationResponder.presentationOptions(forCategory: "mention", appPlaysSounds: true)
                .contains(.sound))
    }

    @Test("Only an unfiltered direct mention brings the chime")
    func directMessageChime() throws {
        func arrival(
            _ kind: NotificationKind, visibility: Visibility?, hidden: Bool = false
        ) throws -> StoredNotification {
            let payload = NotificationPayload(
                title: "", body: "", avatarURL: nil, accountHandle: "", statusID: "42",
                visibility: visibility, hiddenByFilter: hidden)
            return StoredNotification(
                serverID: UUID().uuidString, isGroup: false, kind: kind, createdAt: Date(),
                groupCount: 1, payload: try AlohaJSON.encoder.encode(payload),
                statusServerID: "42")
        }
        #expect(SyncEngine.bringsDirectMessage([try arrival(.mention, visibility: .direct)]))
        #expect(!SyncEngine.bringsDirectMessage([try arrival(.mention, visibility: .public)]))
        #expect(!SyncEngine.bringsDirectMessage([try arrival(.favourite, visibility: .direct)]))
        #expect(
            !SyncEngine.bringsDirectMessage([
                try arrival(.mention, visibility: .direct, hidden: true)
            ]))
        #expect(!SyncEngine.bringsDirectMessage([]))
    }

    @Test("A direct message wears its own category; other mentions the mention one")
    func directMessageCategory() {
        #expect(NotificationAlert.category(for: .mention, isDirect: true) == "direct")
        #expect(NotificationAlert.category(for: .mention) == "mention")
        // Only a mention can be a direct message to answer.
        #expect(NotificationAlert.category(for: .favourite, isDirect: true) == "generic")
    }

    @Test("A reply to a direct message from the Lock Screen or the watch stays direct")
    func directReplyStaysDirect() {
        let draft = NotificationResponder.replyDraft(
            typed: "on my way", to: status(visibility: .direct), viewerHandle: "me",
            defaultVisibility: .public)
        #expect(draft.visibility == .direct)
        #expect(draft.inReplyToID == "42")
        #expect(draft.text == "@alice@remote.test on my way")
    }

    @Test("A stored notification knows whether its post is a direct message")
    func payloadVisibility() throws {
        let payload = NotificationPayload(
            title: "", body: "", avatarURL: nil, accountHandle: "", statusID: "42",
            visibility: .direct)
        let data = try AlohaJSON.encoder.encode(payload)
        #expect(NotificationPayload.decode(data)?.isDirect == true)
        // Bytes an older build stored have no visibility, and are no DM.
        let older = Data(#"{"title":"","body":"","accountHandle":"","statusID":"1"}"#.utf8)
        #expect(NotificationPayload.decode(older)?.isDirect == false)
    }
}

/// Typed on the lock screen, a reply exists nowhere else, and it was dropped
/// without a word when its account or its post could not be loaded.
@Suite("A lock-screen reply that cannot be sent")
@MainActor
struct UnsentReplyTests {
    /// Refuses everything, as with no network.
    private struct Offline: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw APIError.transport(URLError(.notConnectedToInternet))
        }
        func removeCachedResponses() {}
    }

    private func environment() -> AppEnvironment {
        AppEnvironment(
            container: StoreContainer.make(inMemory: true), transport: Offline(),
            credentials: CredentialStore(inMemory: true))
    }

    private func signIn(_ environment: AppEnvironment) async throws -> AccountSession {
        let base = try #require(URL(string: "https://cloud.example.test/"))
        return try await environment.addAccount(
            instanceHost: "cloud.example.test", apiBase: base,
            account: Account(id: "1", username: "me", acct: "me"),
            capabilities: .minimal(apiBase: base), token: "token")
    }

    /// The notifications raised for a reply typed to post 42.
    private func answer(
        _ environment: AppEnvironment, accountID: UUID, statusID: String = "42"
    ) async -> [UNNotificationRequest] {
        var raised: [UNNotificationRequest] = []
        await NotificationResponder.respond(
            NotificationReply(
                actionIdentifier: "reply",
                userInfo: ["accountID": accountID.uuidString, "statusID": statusID],
                typedText: " on my way "),
            environment: environment, raise: { raised.append($0) })
        return raised
    }

    @Test("The post cannot be loaded: the reply is a draft, addressed as the mention was")
    func postCannotBeLoaded() async throws {
        let environment = environment()
        let session = try await signIn(environment)
        let payload = NotificationPayload(
            title: "", body: "", avatarURL: nil, accountHandle: "alice@remote.test",
            statusID: "42", visibility: .private)
        _ = try await session.supportStore.storeNotifications(
            [
                StoredNotification(
                    serverID: "n1", isGroup: false, kind: .mention, createdAt: Date(),
                    groupCount: 1, payload: try AlohaJSON.encoder.encode(payload),
                    statusServerID: "42")
            ], accountID: session.id)

        let raised = await answer(environment, accountID: session.id)

        let draft = try #require(
            try await session.supportStore.drafts(accountID: session.id).first)
        #expect(draft.text == "@alice@remote.test on my way")
        #expect(draft.inReplyToID == "42")
        #expect(draft.visibility == .private)
        #expect(!draft.queuedForSend)
        #expect(raised.map(\.content.body) == ["on my way"])
    }

    @Test("Nothing is known about the post: the draft goes to nobody by accident")
    func unknownAudience() async throws {
        let environment = environment()
        let session = try await signIn(environment)

        let raised = await answer(environment, accountID: session.id)

        let draft = try #require(
            try await session.supportStore.drafts(accountID: session.id).first)
        #expect(draft.text == "on my way")
        #expect(draft.visibility == .direct)
        #expect(raised.count == 1)
    }

    @Test("The account is not here: the text is handed back")
    func accountIsMissing() async {
        let raised = await answer(environment(), accountID: UUID())
        #expect(raised.map(\.content.body) == ["on my way"])
        #expect(raised.first?.content.userInfo.isEmpty == true)
    }
}

/// Every local notification used to be silent: the one line that set a sound
/// only ever set none.
@Suite("Notification sound")
struct NotificationSoundTests {
    @Test("A mention sounds, as it does in the foreground")
    func mentionSounds() {
        #expect(LocalNotifier.sound(for: .mention) != nil)
        #expect(
            NotificationResponder.presentationOptions(forCategory: "mention").contains(.sound))
    }

    @Test("Favourites, boosts and follows arrive silently")
    func passiveKindsAreSilent() {
        for kind in [NotificationKind.favourite, .reblog, .follow, .poll] {
            #expect(LocalNotifier.sound(for: kind) == nil)
        }
    }
}
