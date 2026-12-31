// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import Foundation

/// Actions that reach the server. Optimistic where the answer is predictable,
/// reconciled against what comes back, reverted with an explanation on failure
/// (docs/08 §8).
///
/// On the main actor: every action updates the session and the visible
/// rows, which SwiftUI reads there.
@MainActor
public enum StatusActions {

    // MARK: - Nextcloud Social extras

    /// Archive is Pixelfed's: the post leaves the profile and the timelines
    /// but is neither deleted nor federated as gone. The server answers
    /// `{code: 200}` rather than a status, so the local copy is updated by
    /// hand and the row is taken out of the cache while archived.
    static func archive(_ status: Status, session: AccountSession) async {
        let target = status.displayed
        let isArchived = target.archived == true
        let endpoint =
            isArchived
            ? Endpoint.statusExtras.unarchive(target.id)
            : Endpoint.statusExtras.archive(target.id)
        do {
            _ = try await session.client.send(endpoint)
        } catch {
            await refuse(
                error,
                saying: isArchived
                    ? String(
                        localized: "The post could not be restored. Please try again.",
                        bundle: .module)
                    : String(
                        localized: "The post could not be archived.", bundle: .module,
                        comment: "Archive failure"),
                session: session)
            return
        }
        // The server has done it; a cache that could not be written is
        // repaired by the next refresh.
        var updated = target
        updated.archived = !isArchived
        if isArchived {
            try? await session.timelineStore.updateStatus(accountID: session.id, status: updated)
        } else {
            try? await session.timelineStore.deleteStatus(
                accountID: session.id, serverID: target.id)
        }
    }

    /// Pin to, or unpin from, the profile. Mastodon's own route pair.
    static func pin(_ status: Status, session: AccountSession) async {
        await toggle(status: status, session: session, on: status.displayed.pinned ? .unpin : .pin)
    }

    /// PeerTube's thumbs-down, on a video. Optimistic, like a favourite.
    static func dislike(_ status: Status, session: AccountSession) async {
        let target = status.displayed
        let endpoint =
            target.disliked
            ? Endpoint.statusExtras.undislike(target.id)
            : Endpoint.statusExtras.dislike(target.id)
        var optimistic = target
        optimistic.disliked.toggle()
        optimistic.dislikesCount = max(0, target.dislikesCount + (target.disliked ? -1 : 1))
        await change(
            target, optimistic: optimistic, by: endpoint,
            failure: target.disliked
                ? String(
                    localized: "The dislike could not be removed.", bundle: .module,
                    comment: "Remove dislike failure")
                : String(
                    localized: "The dislike did not go through.", bundle: .module,
                    comment: "Dislike failure"),
            session: session)
    }

    /// Who may reply, changed after posting. The server answers the status,
    /// which is written back as it is rather than as it was guessed.
    static func setReplyPolicy(
        _ status: Status, _ policy: ReplyPolicy, session: AccountSession
    ) async {
        let target = status.displayed
        await change(
            target, optimistic: nil,
            by: Endpoint.replyControls.setReplyPolicy(target.id, policy),
            failure: String(
                localized: "Who can reply could not be changed.", bundle: .module,
                comment: "Reply policy failure"),
            session: session)
    }

    /// Hides a reply to one of the reader's own posts, or shows it again.
    /// Optimistic: the row collapses at once, and comes back if refused.
    static func hideReply(_ status: Status, session: AccountSession) async {
        let target = status.displayed
        let hide = !target.isHiddenByAuthor
        var optimistic = target
        optimistic.hiddenByAuthor = hide
        NotificationCenter.default.post(name: replyVisibilityChanged, object: optimistic)
        let settled = await change(
            target, optimistic: optimistic,
            by: hide
                ? Endpoint.replyControls.hide(target.id)
                : Endpoint.replyControls.unhide(target.id),
            failure: hide
                ? String(
                    localized: "The reply could not be hidden.", bundle: .module,
                    comment: "Hide reply failure")
                : String(
                    localized: "The reply could not be shown again.", bundle: .module,
                    comment: "Unhide reply failure"),
            session: session)
        NotificationCenter.default.post(name: replyVisibilityChanged, object: settled)
    }

    /// One change to a post: shown at once where its outcome is predictable,
    /// then the server's copy — or the original put back, with a word, when
    /// the server refuses.
    ///
    /// - Returns: the post as it now stands.
    @discardableResult
    private static func change(
        _ target: Status, optimistic: Status?, by endpoint: Endpoint,
        failure: @autoclosure () -> String, session: AccountSession
    ) async -> Status {
        if let optimistic {
            try? await session.timelineStore.updateStatus(
                accountID: session.id, status: optimistic, provisional: true)
        }
        do {
            let updated = try await session.client.decode(Status.self, from: endpoint).displayed
            try? await session.timelineStore.updateStatus(accountID: session.id, status: updated)
            return updated
        } catch {
            if optimistic != nil {
                try? await session.timelineStore.updateStatus(accountID: session.id, status: target)
            }
            await refuse(error, saying: failure(), session: session)
            return target
        }
    }

    /// Says what did not happen. A request that was called off is not news.
    private static func refuse(
        _ error: any Error, saying failure: String, session: AccountSession
    ) async {
        await session.handle(error)
        if case APIError.cancelled = error { return }
        // The one cue that is not a reward: something the reader did did not
        // stick, and the toast alone is easy to miss while looking elsewhere.
        Senses.shared.feel(.failure)
        ActionFeedback.shared.report(failureMessage(error, fallback: failure))
    }

    /// Posted with the reply as it now stands, so a thread on screen — which
    /// holds its replies itself rather than reading the cache — can follow.
    public static let replyVisibilityChanged = Notification.Name(
        "alohasocial.reply.visibilityChanged")

    public static func perform(_ action: StatusRowAction, session: AccountSession) async {
        // A cue for the things a finger does to a post: the action's own
        // tick when it turns on, and a softer release when it is taken back
        // (docs/05 §2).
        cue(for: action)

        switch action {
        case .favourite(let status):
            await toggle(
                status: status, session: session,
                on: status.displayed.favourited ? .unfavourite : .favourite)
        case .boost(let status):
            await toggle(
                status: status, session: session,
                on: status.displayed.reblogged ? .unreblog : .reblog)
        case .bookmark(let status):
            await toggle(
                status: status, session: session,
                on: status.displayed.bookmarked ? .unbookmark : .bookmark)
        case .muteConversation(let status):
            await toggle(
                status: status, session: session,
                on: status.displayed.muted ? .unmute : .mute)
        case .vote(let status, let choices):
            await vote(on: status, choices: choices, session: session)
        case .react(let status, let name, let add):
            await react(status, name: name, add: add, session: session)
        case .archive(let status):
            await archive(status, session: session)
        case .pin(let status):
            await pin(status, session: session)
        case .dislike(let status):
            await dislike(status, session: session)
        case .setReplyPolicy(let status, let policy):
            await setReplyPolicy(status, policy, session: session)
        case .hideReply(let status):
            await hideReply(status, session: session)

        // Answered by the shell, because each presents something or navigates.
        // Listed rather than left to a `default:` — a bare default is how six
        // actions silently did nothing, and an exhaustive switch makes the next
        // added case a compile error instead of a dead menu item.
        case .open, .peek, .watch, .reply, .openProfile, .openMedia, .openCard, .followLink,
            .report, .share, .translate, .edit, .delete, .redraft, .block, .mute,
            .quote, .showDelivery, .showEditHistory, .quoteControls, .tagPeople,
            .addToCollection, .addToList, .shareImage, .read:
            break
        }
    }

    @MainActor
    private static func cue(for action: StatusRowAction) {
        switch action {
        case .favourite(let status) where !status.displayed.favourited:
            Senses.shared.feel(.like)
        case .favourite(let status) where status.displayed.favourited:
            // Taking one back is a release, not a second like: the same
            // moment, one step quieter (docs/05 §2).
            Senses.shared.feel(.unlike)
        case .boost(let status) where !status.displayed.reblogged:
            Senses.shared.feel(.interact)
        case .boost(let status) where status.displayed.reblogged:
            Senses.shared.feel(.unlike)
        case .bookmark(let status) where !status.displayed.bookmarked:
            Senses.shared.feel(.save)
        case .bookmark(let status) where status.displayed.bookmarked:
            Senses.shared.feel(.unlike)
        case .react(_, _, let add) where add:
            Senses.shared.feel(.interact)
        case .vote:
            Senses.shared.feel(.select)
        default:
            break
        }
    }

    /// An edit composer must load the original plain text, never the rendered
    /// HTML (docs/07 §8).
    public static func source(
        of status: Status, session: AccountSession
    ) async -> StatusSource? {
        do {
            return try await session.client.decode(
                StatusSource.self, from: Endpoint.statuses.source(status.displayed.id))
        } catch {
            await session.handle(error)
            return nil
        }
    }

    /// Deletes a post, and says so when the server would not. The row only
    /// leaves the cache once the server has agreed, so a refusal leaves
    /// nothing to put back — but it must be heard: a post the person believes
    /// gone while it is still public is the worst way this can fail.
    ///
    /// - Returns: nil when deleted, otherwise what to tell the person.
    @discardableResult
    public static func delete(_ status: Status, session: AccountSession) async -> String? {
        do {
            _ = try await session.client.send(Endpoint.statuses.delete(status.displayed.id))
        } catch {
            await session.handle(error)
            return failureMessage(
                error,
                fallback: String(
                    localized: "The post could not be deleted. It is still up.",
                    bundle: .module, comment: "Delete failure"))
        }
        // The server has deleted it; a cache that could not be written is
        // repaired by the next refresh and is not the person's problem.
        try? await session.timelineStore.deleteStatus(
            accountID: session.id, serverID: status.displayed.id)
        return nil
    }

    /// Blocking and muting both take effect locally at once — a person who has
    /// just blocked somebody should not keep seeing them while a refresh
    /// happens (docs/11 §1.3). The store announces what it removed, and every
    /// list on screen drops those rows (`StatusRemovals`); a deletion goes
    /// the same way.
    ///
    /// - Returns: nil when it took effect, otherwise what to tell the person.
    ///   A block that failed without a word leaves somebody able to reach a
    ///   person who believes they no longer can, so a failure is always said.
    @discardableResult
    public static func moderate(
        _ request: ModerationRequest, session: AccountSession
    ) async -> String? {
        await moderate(request.kind, account: request.account.id, session: session)
    }

    /// The same, for a block or mute that does not come from a confirmation
    /// — the "also block" after a report.
    @discardableResult
    static func moderate(
        _ kind: ModerationRequest.Kind, account accountID: String, session: AccountSession
    ) async -> String? {
        do {
            _ = try await session.client.decode(
                Relationship.self, from: moderationEndpoint(kind, account: accountID))
        } catch {
            await session.handle(error)
            return failureMessage(error, fallback: moderationFailure(kind))
        }
        try? await session.timelineStore.removeEverything(
            fromAccount: accountID, accountID: session.id)
        return nil
    }

    static func moderationEndpoint(_ kind: ModerationRequest.Kind, account: String) -> Endpoint {
        switch kind {
        case .block:
            Endpoint.accounts.simpleAction(account, "block")
        case .mute:
            Endpoint.accounts.mute(account, notifications: true, duration: nil)
        }
    }

    static func moderationFailure(_ kind: ModerationRequest.Kind) -> String {
        switch kind {
        case .block:
            String(
                localized: "The block did not go through. They can still see and reach you.",
                bundle: .module, comment: "Block failure")
        case .mute:
            String(
                localized: "The mute did not go through. Their posts will still appear.",
                bundle: .module, comment: "Mute failure")
        }
    }

    /// Ours first, so the person knows what did not happen, then the server's
    /// own words where it gave some.
    static func failureMessage(_ error: any Error, fallback: String) -> String {
        guard let description = (error as? APIError)?.errorDescription, !description.isEmpty
        else { return fallback }
        return "\(fallback) \(description)"
    }

    /// Emoji reactions are a Nextcloud Social, Misskey and Pleroma extension;
    /// Mastodon has none, which is why the row only appears where detected.
    private static func react(
        _ status: Status, name: String, add: Bool, session: AccountSession
    ) async {
        let target = status.displayed
        await change(
            target, optimistic: reacted(to: target, with: name, add: add),
            by: add
                ? Endpoint.statuses.react(target.id, emoji: name)
                : Endpoint.statuses.unreact(target.id, emoji: name),
            failure: add
                ? String(
                    localized: "The reaction did not go through.", bundle: .module,
                    comment: "Reaction failure")
                : String(
                    localized: "The reaction could not be removed.", bundle: .module,
                    comment: "Remove reaction failure"),
            session: session)
    }

    /// The post with the reader's reaction added or taken back. Nil when it
    /// already stands that way.
    nonisolated static func reacted(
        to target: Status, with name: String, add: Bool
    ) -> Status? {
        var reactions = target.reactions ?? []
        if let index = reactions.firstIndex(where: { $0.name == name }) {
            guard reactions[index].me != add else { return nil }
            reactions[index].me = add
            reactions[index].count += add ? 1 : -1
            if reactions[index].count <= 0 { reactions.remove(at: index) }
        } else {
            guard add else { return nil }
            reactions.append(Status.Reaction(name: name, count: 1, me: true))
        }
        var copy = target
        copy.reactions = reactions
        return copy
    }

    /// Favourite, boost, bookmark and mute: shown at once, sent behind, and
    /// reconciled with the server's answer — or put back, with a word, when
    /// the server refuses (docs/08 §8).
    ///
    /// The optimistic copy goes through the store as a provisional update, so
    /// every list on screen shows it and holds it against pages fetched while
    /// the request is out; the final copy — the server's, or the original
    /// put back — releases it. A pin is not predictable (a server caps how
    /// many there may be), so it waits for the answer, and only says when it
    /// fails.
    private static func toggle(
        status: Status, session: AccountSession, on action: Endpoint.StatusAction
    ) async {
        let target = status.displayed
        let optimistic = optimisticCopy(of: target, for: action)
        if let optimistic {
            try? await session.timelineStore.updateStatus(
                accountID: session.id, status: optimistic, provisional: true)
        }
        do {
            let answer = try await session.client.decode(
                Status.self, from: Endpoint.statuses.action(target.id, action))
            // A boost answers with the boost itself, wrapping the post; the
            // post is what every list shows and what was changed.
            let settled = reconciled(answer.displayed, original: target, optimistic: optimistic)
            try? await session.timelineStore.updateStatus(accountID: session.id, status: settled)
        } catch {
            if optimistic != nil {
                try? await session.timelineStore.updateStatus(accountID: session.id, status: target)
            }
            await refuse(error, saying: toggleFailure(action), session: session)
        }
    }

    /// The post as it will be once the server agrees: the flag flipped and
    /// its count moved with it. Nil for an action whose outcome is not
    /// predictable from here.
    nonisolated static func optimisticCopy(
        of target: Status, for action: Endpoint.StatusAction
    ) -> Status? {
        var copy = target
        switch action {
        case .favourite:
            guard !target.favourited else { return nil }
            copy.favourited = true
            copy.favouritesCount = target.favouritesCount + 1
        case .unfavourite:
            guard target.favourited else { return nil }
            copy.favourited = false
            copy.favouritesCount = max(0, target.favouritesCount - 1)
        case .reblog:
            guard !target.reblogged else { return nil }
            copy.reblogged = true
            copy.reblogsCount = target.reblogsCount + 1
        case .unreblog:
            guard target.reblogged else { return nil }
            copy.reblogged = false
            copy.reblogsCount = max(0, target.reblogsCount - 1)
        case .bookmark: copy.bookmarked = true
        case .unbookmark: copy.bookmarked = false
        case .mute: copy.muted = true
        case .unmute: copy.muted = false
        case .pin, .unpin: return nil
        }
        return copy
    }

    /// The server's answer, which is authoritative — except for a count it
    /// has not moved yet. Mastodon updates counts asynchronously, so the
    /// answer to a favourite can say `favourited: true` beside the count from
    /// before it; taking that literally made the number tick up and back.
    nonisolated static func reconciled(
        _ answer: Status, original: Status, optimistic: Status?
    ) -> Status {
        guard let optimistic else { return answer }
        var settled = answer
        if answer.favourited == optimistic.favourited,
            answer.favourited != original.favourited,
            answer.favouritesCount == original.favouritesCount
        {
            settled.favouritesCount = optimistic.favouritesCount
        }
        if answer.reblogged == optimistic.reblogged,
            answer.reblogged != original.reblogged,
            answer.reblogsCount == original.reblogsCount
        {
            settled.reblogsCount = optimistic.reblogsCount
        }
        return settled
    }

    /// What did not happen, in the reader's terms.
    nonisolated static func toggleFailure(_ action: Endpoint.StatusAction) -> String {
        switch action {
        case .favourite:
            String(
                localized: "The post could not be favorited.", bundle: .module,
                comment: "Favourite failure")
        case .unfavourite:
            String(
                localized: "The post could not be removed from favorites.", bundle: .module,
                comment: "Unfavourite failure")
        case .reblog:
            String(
                localized: "The boost did not go through.", bundle: .module,
                comment: "Boost failure")
        case .unreblog:
            String(
                localized: "The boost could not be undone.", bundle: .module,
                comment: "Undo boost failure")
        case .bookmark:
            String(
                localized: "The bookmark could not be saved.", bundle: .module,
                comment: "Bookmark failure")
        case .unbookmark:
            String(
                localized: "The bookmark could not be removed.", bundle: .module,
                comment: "Remove bookmark failure")
        case .mute:
            String(
                localized: "The conversation could not be muted.",
                bundle: .module, comment: "Mute conversation failure")
        case .unmute:
            String(
                localized: "The conversation could not be unmuted.",
                bundle: .module, comment: "Unmute conversation failure")
        case .pin:
            String(
                localized: "The post could not be pinned.", bundle: .module, comment: "Pin failure")
        case .unpin:
            String(
                localized: "The post could not be unpinned.", bundle: .module,
                comment: "Unpin failure")
        }
    }

    /// Sends a vote and shows the result everywhere the post is drawn
    /// (`PollVotes`). Not optimistic: a vote cannot be taken back, so nothing
    /// says it was counted before the server does.
    private static func vote(
        on status: Status, choices: [Int], session: AccountSession
    ) async {
        let target = status.displayed
        guard let poll = target.poll else { return }
        let key = PollVotes.Key(accountID: session.id, pollID: poll.id)
        // A second tap, or the same post in another window.
        guard PollVotes.shared.begin(key) else { return }
        do {
            let answer = try await session.client.decode(
                Poll.self, from: Endpoint.statuses.vote(pollID: poll.id, choices: choices))
            PollVotes.shared.end(key, with: answer)
            // Onto the cached copy rather than the one tapped: a like may
            // have landed on it while the vote was out.
            let cached = try? await session.timelineStore.statuses(
                accountID: session.id, ids: [target.id])
            var updated = cached?[target.id]?.displayed ?? target
            updated.poll = answer
            try? await session.timelineStore.updateStatus(accountID: session.id, status: updated)
        } catch {
            PollVotes.shared.end(key, with: nil)
            await refuse(
                error,
                saying: String(
                    localized: "Your vote did not go through.", bundle: .module,
                    comment: "Poll vote failure"),
                session: session)
        }
    }
}
