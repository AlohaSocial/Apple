// SPDX-License-Identifier: MIT

import AlohaModels
import Testing

@testable import AlohaUI

@Suite("Conversation read state")
struct ConversationReadTests {
    @Test("A failed read request leaves the unread conversation and badge unchanged")
    func failedReadDoesNotChangeLocalState() {
        let conversation = Conversation(id: "one", unread: true)

        let result = ConversationReadUpdate.individualReadSucceeded(
            conversationID: conversation.id, conversations: [conversation], unreadCount: 1,
            confirmed: false)

        #expect(result.conversations == [conversation])
        #expect(result.unreadCount == 1)
    }

    @Test("A confirmed read clears only its conversation and decrements the badge once")
    func confirmedReadUpdatesOneConversation() {
        let first = Conversation(id: "one", unread: true)
        let second = Conversation(id: "two", unread: true)

        let result = ConversationReadUpdate.individualReadSucceeded(
            conversationID: first.id, conversations: [first, second], unreadCount: 2,
            confirmed: true)

        #expect(result.conversations.map(\.unread) == [false, true])
        #expect(result.unreadCount == 1)
    }

    @Test("Mark all as read changes no local state until confirmed")
    func markAllFailureKeepsUnreadState() {
        let conversations = [Conversation(id: "one", unread: true)]

        let result = ConversationReadUpdate.markAllSucceeded(
            conversations: conversations, unreadCount: 1, confirmed: false)

        #expect(result.conversations == conversations)
        #expect(result.unreadCount == 1)
    }

    @Test("Duplicate conversations within or across pages are appended only once")
    func pageDeduplicationIncludesIncomingDuplicates() {
        let rows = ConversationsView.uniqueConversations(
            [
                Conversation(id: "one"),
                Conversation(id: "one", unread: true),
                Conversation(id: "two"),
            ], existingIDs: ["older"])

        #expect(rows.map(\.id) == ["one", "two"])
    }
}
