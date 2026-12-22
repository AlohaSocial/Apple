// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Observation

/// The votes this app has sent, by account and poll.
///
/// A post is drawn on many screens, and most of them hold their own copy of
/// it: a thread read as an article, a conversation, a search. So a poll asks
/// here how its vote is getting on, and shows the server's answer wherever
/// the post is, rather than waiting for each screen to load the post again.
@MainActor
@Observable
final class PollVotes {
    static let shared = PollVotes()

    struct Key: Hashable, Sendable {
        let accountID: UUID
        let pollID: String
    }

    private var sending: Set<Key> = []
    private var results: [Key: Poll] = [:]

    /// False when this poll's vote is already on its way.
    func begin(_ key: Key) -> Bool {
        sending.insert(key).inserted
    }

    /// The request ended: with the poll as the server now has it, or without
    /// one when the vote did not go through.
    func end(_ key: Key, with poll: Poll?) {
        if let poll { results[key] = poll }
        sending.remove(key)
    }

    func isSending(_ key: Key?) -> Bool {
        key.map(sending.contains) ?? false
    }

    /// The poll to draw for a post's copy of it.
    func current(_ poll: Poll, for key: Key?) -> Poll {
        guard let key else { return poll }
        return Self.newer(of: poll, and: results[key])
    }

    /// The voted copy, for as long as the post's own copy knows nothing of
    /// the vote. A copy that does is at least as new, and one with other
    /// options is a poll the author has changed since, which resets it.
    nonisolated static func newer(of poll: Poll, and voted: Poll?) -> Poll {
        guard let voted, !poll.voted, !poll.expired, poll.multiple == voted.multiple,
            poll.options.map(\.title) == voted.options.map(\.title)
        else { return poll }
        return voted
    }
}
