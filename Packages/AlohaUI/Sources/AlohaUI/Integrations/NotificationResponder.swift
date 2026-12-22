// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import OSLog
import UserNotifications

/// What a person did with one of the app's notifications, reduced to the values
/// that cross into the app: the system's response object is not `Sendable`, and
/// its `userInfo` is `[AnyHashable: Any]`.
public struct NotificationReply: Sendable, Hashable {
    public let actionIdentifier: String
    public let accountID: UUID?
    public let statusID: String?
    /// What was typed into the Reply action, when there was typing to do.
    public let typedText: String

    public init(actionIdentifier: String, userInfo: [AnyHashable: Any], typedText: String?) {
        self.actionIdentifier = actionIdentifier
        // The keys every alert is written with, local or pushed
        // (`NotificationAlert.userInfo`).
        self.accountID = (userInfo[NotificationAlert.accountIDKey] as? String)
            .flatMap(UUID.init(uuidString:))
        let status = userInfo[NotificationAlert.statusIDKey] as? String
        self.statusID = status?.isEmpty == false ? status : nil
        self.typedText = typedText ?? ""
    }

    public init(response: UNNotificationResponse) {
        self.init(
            actionIdentifier: response.actionIdentifier,
            userInfo: response.notification.request.content.userInfo,
            typedText: (response as? UNTextInputNotificationResponse)?.userText)
    }
}

/// Carries out a notification's action, on every platform that raises them.
///
/// The iOS app delegate and the Mac one both hand over here, so the lock screen
/// and Notification Centre on a Mac cannot answer the same tap differently.
@MainActor
public enum NotificationResponder {
    private static let logger = Logger(subsystem: "social.aloha.app", category: "notifications")

    /// Answers a tap or an action button.
    ///
    /// An action can arrive before any window exists — a reply sent from the
    /// lock screen launches the app in the background — so the accounts are
    /// loaded here rather than assumed.
    ///
    /// `raise` puts an unsent reply's notification up; tests replace it, as
    /// there is no notification centre without an app.
    public static func respond(
        _ reply: NotificationReply, environment: AppEnvironment,
        raise: @MainActor (UNNotificationRequest) async -> Void = NotificationResponder.raise
    ) async {
        guard reply.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
        await environment.loadIfNeeded()

        if reply.actionIdentifier == UNNotificationDefaultActionIdentifier {
            open(reply, environment: environment)
            return
        }

        let session = environment.sessions.first { $0.id == reply.accountID }
        let typed = reply.typedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isTypedReply = reply.actionIdentifier == "reply" && !typed.isEmpty

        guard let session, let statusID = reply.statusID else {
            if isTypedReply {
                await keep(typed, replyingTo: reply.statusID, session: session, raise: raise)
            }
            return
        }
        guard let status = await status(statusID, session: session) else {
            if isTypedReply {
                await keep(typed, replyingTo: statusID, session: session, raise: raise)
            }
            return
        }

        switch reply.actionIdentifier {
        case "favourite": await StatusActions.perform(.favourite(status), session: session)
        case "boost": await StatusActions.perform(.boost(status), session: session)
        case "muteConversation":
            await StatusActions.perform(.muteConversation(status), session: session)
        case "reply":
            if typed.isEmpty {
                // Nothing typed: open the thread rather than guess at a body.
                open(reply, environment: environment)
            } else {
                await sendReply(typed, to: status, session: session, raise: raise)
            }
        default: break
        }
    }

    /// How a notification raised while the app is in front is shown.
    ///
    /// A mention is somebody talking to you, so it still gets its banner. The
    /// rest — likes, boosts, follows, a digest — goes quietly into Notification
    /// Centre: the person is already reading the app, and a banner over the
    /// timeline for a favourite is the interruption the digest exists to avoid
    /// (docs/08 §8).
    ///
    /// A direct message keeps its banner but drops the system sound when the
    /// app's own sounds are on: the app plays its chime for it (`SyncEngine`),
    /// and both at once rang twice.
    public nonisolated static func presentationOptions(
        forCategory category: String, appPlaysSounds: Bool? = nil
    ) -> UNNotificationPresentationOptions {
        guard NotificationAlert.isConversation(category: category) else { return [.list] }
        if appPlaysSounds ?? Senses.storedSoundsEnabled,
            category == NotificationAlert.directMessageCategory
        {
            return [.banner, .list]
        }
        return [.banner, .list, .sound]
    }

    /// Where a tap lands: the post the notification is about, or the
    /// notifications screen for the ones that are about no post (a follow, a
    /// digest summary).
    nonisolated static func route(forTapOn statusID: String?) -> Route {
        statusID.map { Route.thread(statusID: $0) } ?? .notifications
    }

    /// The text that is actually posted for a reply typed on the lock screen.
    ///
    /// The composer starts a reply with the people in the conversation, and a
    /// reply sent without them reaches nobody on the other server — so the
    /// same mentions go in front of what was typed, minus any the person typed
    /// themselves and minus the replier.
    nonisolated static func replyText(
        typed: String, to status: Status, viewerHandle: String?
    ) -> String {
        let typedLowercased = typed.lowercased()
        let missing = status.replyMentions(excluding: viewerHandle).filter { handle in
            !typedLowercased.contains("@\(handle.lowercased())")
        }
        guard !missing.isEmpty else { return typed }
        return missing.map { "@\($0)" }.joined(separator: " ") + " " + typed
    }

    /// The draft a lock-screen reply posts. A reply is never less restrictive
    /// than what it answers, and keeps the content warning it was written
    /// under, as the composer would.
    nonisolated static func replyDraft(
        typed: String, to status: Status, viewerHandle: String?, defaultVisibility: Visibility
    ) -> StatusPost {
        let target = status.displayed
        return StatusPost(
            text: replyText(typed: typed, to: status, viewerHandle: viewerHandle),
            visibility: status.replyVisibility(default: defaultVisibility),
            spoilerText: target.spoilerText.isEmpty ? nil : target.spoilerText,
            sensitive: target.sensitive,
            inReplyToID: target.id)
    }

    // MARK: - Private

    private static func open(_ reply: NotificationReply, environment: AppEnvironment) {
        // The notification belongs to one account; opening it under another
        // would show a post that account cannot act on, or not at all.
        if let accountID = reply.accountID { environment.setActiveAccount(accountID) }
        IntentNavigation.enqueue(route(forTapOn: reply.statusID))
    }

    /// The cached copy where there is one, the server's otherwise: a
    /// notification can name a post that never reached a cached timeline.
    private static func status(_ id: String, session: AccountSession) async -> Status? {
        if let cached = try? await session.timelineStore.statuses(
            accountID: session.id, ids: [id])[id]
        {
            return cached
        }
        return try? await session.client.decode(Status.self, from: Endpoint.statuses.status(id))
    }

    private static func sendReply(
        _ typed: String, to status: Status, session: AccountSession,
        raise: @MainActor (UNNotificationRequest) async -> Void
    ) async {
        let draft = replyDraft(
            typed: typed, to: status, viewerHandle: session.snapshot.handle,
            defaultVisibility: session.settings.defaultVisibility)
        do {
            let posted = try await session.client.decode(
                Status.self, from: Endpoint.composing.post(draft))
            session.notePosted(posted)
        } catch {
            logger.error(
                "lock-screen reply failed: \(String(describing: error), privacy: .public)")
            // What was typed on the lock screen exists nowhere else, so a
            // failure hands it back rather than dropping it.
            await raise(
                unsentReply(draft.text, statusID: status.displayed.id, accountID: session.id))
        }
    }

    /// A reply that cannot be sent because its post or its account could not
    /// be loaded: a draft where there is an account to keep it, and handed
    /// back in a notification either way.
    ///
    /// The draft is addressed and as private as the stored notification says.
    /// Without one its audience is unknown, and the narrowest is the safe one.
    private static func keep(
        _ typed: String, replyingTo statusID: String?, session: AccountSession?,
        raise: @MainActor (UNNotificationRequest) async -> Void
    ) async {
        logger.error("lock-screen reply kept: its post or account could not be loaded")
        if let session {
            var text = typed
            var visibility = Visibility.direct
            if let statusID,
                let mention = try? await session.supportStore.mention(
                    accountID: session.id, statusID: statusID)
            {
                visibility = mention.visibility ?? .direct
                let handle = mention.accountHandle
                if !handle.isEmpty, !typed.lowercased().contains("@\(handle.lowercased())") {
                    text = "@\(handle) \(typed)"
                }
            }
            do {
                _ = try await session.supportStore.saveDraft(
                    DraftSnapshot(
                        accountID: session.id, text: text, visibility: visibility,
                        inReplyToID: statusID))
            } catch {
                logger.error(
                    "saving it failed: \(String(describing: error), privacy: .public)")
            }
        }
        await raise(unsentReply(typed, statusID: statusID, accountID: session?.id))
    }

    /// The notification that gives an unsent reply's text back.
    nonisolated static func unsentReply(
        _ text: String, statusID: String?, accountID: UUID?
    ) -> UNNotificationRequest {
        // Without a post there is nothing to tell two replies apart by, and
        // one must not replace the other.
        let id = "unsent-\(statusID ?? UUID().uuidString)"
        let content = UNMutableNotificationContent()
        content.title = String(
            localized: "Your reply wasn't sent", bundle: .module,
            comment: "Notification title after a failed reply")
        content.body = text
        content.categoryIdentifier = NotificationAlert.genericCategory
        if let accountID {
            content.userInfo = NotificationAlert.userInfo(
                accountID: accountID, statusID: statusID, notificationID: id)
        }
        return UNNotificationRequest(
            identifier: accountID.map { "\($0.uuidString)-\(id)" } ?? id, content: content,
            trigger: nil)
    }

    public static func raise(_ request: UNNotificationRequest) async {
        try? await UNUserNotificationCenter.current().add(request)
    }
}
