// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaStore
import Foundation
import OSLog
import UserNotifications

/// Raises the app's own notifications from what polling found, because the
/// server cannot push (docs/08 §5).
public struct LocalNotifier: Sendable {
    /// `UNUserNotificationCenter` is a non-`Sendable` singleton that is safe to
    /// reach from anywhere, so it is fetched per call rather than stored.
    private var center: UNUserNotificationCenter { .current() }
    private let logger = Logger(subsystem: "social.aloha.app", category: "notifications")

    public init() {}

    public func requestAuthorisation() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    public func registerCategories() {
        // A text field rather than a button that opens the app: answered in
        // place on the Lock Screen, and on Apple Watch — where a mirrored
        // alert offers dictation, Scribble and emoji for it — and sent from
        // here by `NotificationResponder`, under the alert's account.
        let reply = UNTextInputNotificationAction(
            identifier: "reply",
            title: String(localized: "Reply", bundle: .module, comment: "Notification action"),
            options: [],
            textInputButtonTitle: String(
                localized: "Send", bundle: .module, comment: "Notification action"),
            textInputPlaceholder: "")
        // Acting as the account from the Lock Screen asks for the device to
        // be unlocked first, so whoever picks the phone up cannot boost or
        // mute in its owner's name. Reply stays open, as the system's own
        // messaging does.
        let favourite = UNNotificationAction(
            identifier: "favourite",
            title: String(localized: "Favorite", bundle: .module, comment: "Notification action"),
            options: [.authenticationRequired])
        let boost = UNNotificationAction(
            identifier: "boost",
            title: String(localized: "Boost", bundle: .module, comment: "Notification action"),
            options: [.authenticationRequired])
        // "Mute conversation" on mention/reply notifications (Issue #3).
        let muteConversation = UNNotificationAction(
            identifier: "muteConversation",
            title: String(
                localized: "Mute conversation", bundle: .module, comment: "Notification action"),
            options: [.destructive, .authenticationRequired])

        // One category, because a reply is a mention: Mastodon's API has no
        // "reply" kind, so every notification that can be replied to arrives
        // as a mention and wears this category's actions.
        // Pushes name the same categories (`NotificationAlert`), so a mention
        // that arrived through Nextcloud's proxy carries the same actions.
        let mention = UNNotificationCategory(
            identifier: NotificationAlert.mentionCategory,
            actions: [reply, favourite, boost, muteConversation],
            intentIdentifiers: [], options: [])
        let generic = UNNotificationCategory(
            identifier: NotificationAlert.genericCategory, actions: [], intentIdentifiers: [],
            options: [])
        // A direct message is a mention whose post is direct: the same
        // Reply, sent back as direct (`NotificationResponder.replyDraft`),
        // and no Boost, which a direct post refuses.
        let direct = UNNotificationCategory(
            identifier: NotificationAlert.directMessageCategory,
            actions: [reply, favourite, muteConversation],
            intentIdentifiers: [], options: [])

        center.setNotificationCategories([mention, generic, direct])
    }

    /// Returns the ids that were actually announced, so the caller can mark
    /// exactly those and no others.
    @discardableResult
    public func announce(
        _ notifications: [StoredNotification],
        session: AccountSession,
        isQuiet: Bool,
        showAccountName: Bool
    ) async -> [String] {
        let enabled = session.settings.localNotificationKinds
        // A kind the person switched off is a decision, not a hold: it is
        // reported as handled, so it never waits in the queue a poll offers
        // again (SupportStore.pendingAnnouncements), crowding out what is
        // only held back by quiet hours or a Focus.
        //
        // So is a notification about a post a hide filter covers: the list
        // leaves it out, and an alert must not read it out instead.
        let switchedOff = notifications.filter {
            !enabled.contains($0.kind.rawValue)
                || NotificationPayload.decode($0.payload)?.isHiddenByFilter == true
        }
        .map(\.serverID)
        // What the Focus filters out is held, as quiet hours hold it: not
        // reported as announced, so it comes through once the Focus ends.
        let focus = FocusFilterState.current
        // What a push already put on screen is done: raising it again from
        // the poll would show the same mention twice (docs/08 §5).
        let pushed = NotificationAlert.pushAnnounced(accountID: session.id)
        let alreadyPushed = notifications.filter { pushed.contains($0.serverID) }.map(\.serverID)
        let eligible = notifications.filter {
            enabled.contains($0.kind.rawValue) && focus.allows(kind: $0.kind, accountID: session.id)
                && !pushed.contains($0.serverID) && !switchedOff.contains($0.serverID)
        }
        let authorization = await center.notificationSettings().authorizationStatus
        guard authorization == .authorized || authorization == .provisional else {
            return eligible.map(\.serverID) + switchedOff + alreadyPushed
        }
        var announced: [String] = []

        let deliveryMode = session.settings.notificationDeliveryMode
        let digestTimes = session.settings.digestTimes.isEmpty ? [8] : session.settings.digestTimes
        let quietStart = session.settings.quietHoursStart
        let quietEnd = session.settings.quietHoursEnd

        let announcements = isQuiet ? [] : eligible

        if deliveryMode == .digest {
            // A mention is the thing somebody wants answered, so it always
            // comes through immediately even in digest mode. Everything else
            // waits for the next digest time and is posted there as ONE
            // summary, grouped by kind — not as seventeen separate
            // notifications at the same minute (docs/08 §8).
            let breaking = announcements.filter { $0.kind == NotificationKind.mention }
            for notification in breaking {
                let content = content(
                    for: notification, session: session, showAccountName: showAccountName)
                let request = UNNotificationRequest(
                    identifier: "\(session.id.uuidString)-\(notification.serverID)",
                    content: content, trigger: nil)
                do {
                    try await center.add(request)
                    announced.append(notification.serverID)
                } catch {
                    logger.error(
                        "could not raise a notification: \(String(describing: error), privacy: .public)"
                    )
                }
            }
            let held = announcements.filter { $0.kind != NotificationKind.mention }
            do {
                try await postDigestSummary(
                    held, session: session, times: digestTimes, quietStart: quietStart,
                    quietEnd: quietEnd)
            } catch {
                // A summary that could not be scheduled is not a reason to
                // drop the notifications: UNUserNotificationCenter keeps the
                // running summary, and the next poll will try again. The rows
                // are still marked announced so they are not re-announced.
                logger.error(
                    "could not post a digest summary: \(String(describing: error), privacy: .public)"
                )
            }
            announced.append(contentsOf: held.map { $0.serverID })
            return announced + switchedOff + alreadyPushed
        }

        for notification in announcements {
            let content = content(
                for: notification, session: session, showAccountName: showAccountName)
            let request = UNNotificationRequest(
                identifier: "\(session.id.uuidString)-\(notification.serverID)",
                content: content, trigger: nil)

            do {
                try await center.add(request)
                announced.append(notification.serverID)
            } catch {
                logger.error(
                    "could not raise a notification: \(String(describing: error), privacy: .public)"
                )
            }
        }
        return announced + switchedOff + alreadyPushed
    }

    /// One request for everything held since the last digest.
    ///
    /// The id is the digest *time*, not a notification: a later poll replaces
    /// the pending summary rather than stacking a second one, which means a
    /// person who receives four things through the day gets one notification
    /// at 08:00 that says what they were, not four.
    ///
    /// The running totals live in the request's own `userInfo`: a replace
    /// needs to know what the previous summary said, or the count would go
    /// back down each time.
    private func postDigestSummary(
        _ held: [StoredNotification],
        session: AccountSession,
        times: [Int],
        quietStart: Int?,
        quietEnd: Int?
    ) async throws {
        guard !held.isEmpty else { return }
        guard
            let trigger = nextDigestTrigger(
                times: times, quietStart: quietStart, quietEnd: quietEnd),
            let nextDate = trigger.nextTriggerDate()
        else { return }

        // One identity per digest time, so successive polls replace.
        let digestID = "\(session.id.uuidString)-digest-\(Int(nextDate.timeIntervalSince1970))"

        // Whatever is already pending for this digest, plus what arrived now.
        let pendingCounts = await pendingDigestCounts(withIDs: [digestID])
        var totals = pendingCounts.first ?? [:]
        for notification in held {
            totals[notification.kind.rawValue, default: 0] += 1
        }

        let content = UNMutableNotificationContent()
        let total = totals.values.reduce(0, +)
        content.title =
            total == 1
            ? String(localized: "1 notification", bundle: .module, comment: "Digest summary title")
            : String(
                localized: "\(total) notifications",
                bundle: .module, comment: "Digest summary title")
        content.body =
            totals
            .sorted { $0.key < $1.key }
            .compactMap { NotificationKind(rawValue: $0.key) }
            .map { Self.digestPart($0, count: totals[$0.rawValue] ?? 0) }
            .joined(separator: " · ")
        // A summary is not a conversation, so it does not need a sound and
        // does not interrupt: it is the day's mail, not a message.
        content.sound = nil
        content.interruptionLevel = .passive
        content.filterCriteria = session.id.uuidString
        // The same thread the server's digest and hourly bundle use, so
        // summaries stack together whichever side wrote them.
        content.threadIdentifier = NotificationAlert.summaryThreadIdentifier(accountID: session.id)
        content.userInfo = [
            NotificationAlert.accountIDKey: session.id.uuidString,
            "digestCounts": totals,
        ]

        let request = UNNotificationRequest(
            identifier: digestID, content: content, trigger: trigger)
        try await center.add(request)
    }

    /// The pending summaries this app has already scheduled for the given ids.
    ///
    /// `UNNotificationRequest` is not Sendable, so the counts are read inside
    /// the centre's callback and only `[String: Int]` crosses the boundary.
    private func pendingDigestCounts(withIDs: [String]) async -> [[String: Int]] {
        await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                let counts =
                    requests
                    .filter { withIDs.contains($0.identifier) }
                    .compactMap {
                        $0.content.userInfo["digestCounts"] as? [String: Int]
                    }
                continuation.resume(returning: counts)
            }
        }
    }

    /// A notification kind as it reads in a summary line: "5 favorites".
    static func digestPart(_ kind: NotificationKind, count: Int) -> String {
        // Agreement is only applied to attributed text.
        let text =
            switch kind {
            case .mention:
                AttributedString(
                    localized: "^[\(count) mention](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .reblog:
                AttributedString(
                    localized: "^[\(count) boost](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .favourite:
                AttributedString(
                    localized: "^[\(count) favorite](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .follow:
                AttributedString(
                    localized: "^[\(count) follow](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .followRequest:
                AttributedString(
                    localized: "^[\(count) request](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .poll:
                AttributedString(
                    localized: "^[\(count) poll](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .status:
                AttributedString(
                    localized: "^[\(count) reply](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .update:
                AttributedString(
                    localized: "^[\(count) update](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .adminSignUp:
                AttributedString(
                    localized: "^[\(count) sign-up](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .adminReport:
                AttributedString(
                    localized: "^[\(count) report](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .moderationWarning:
                AttributedString(
                    localized: "^[\(count) warning](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .severedRelationships:
                AttributedString(
                    localized: "^[\(count) separation](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .annualReport:
                AttributedString(
                    localized: "^[\(count) report](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .storyReaction:
                AttributedString(
                    localized: "^[\(count) reaction](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .storyComment:
                AttributedString(
                    localized: "^[\(count) short reply](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .tagged:
                AttributedString(
                    localized: "^[\(count) photo tag](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            case .blueskyRepostLiked, .blueskyRepostReposted, .blueskyVerified,
                .blueskyUnverified, .blueskyStarterPackJoined:
                AttributedString(
                    localized: "^[\(count) Bluesky update](inflect: true)", bundle: .module,
                    comment: "Digest summary kind")
            default:
                // Everything this app has no name for — the kinds a newer server
                // can add — reads as the server's own raw value rather than being
                // dropped by a switch that must be exhaustive.
                AttributedString("\(count) \(kind.rawValue)")
            }
        return String(text.characters)
    }

    /// The content for one notification, as it is announced on its own.
    private func content(
        for notification: StoredNotification, session: AccountSession,
        showAccountName: Bool
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        let payload = NotificationPayload.decode(notification.payload)

        content.title = title(for: notification, payload: payload)
        content.body = payload?.body ?? ""
        if showAccountName { content.subtitle = session.snapshot.qualifiedHandle }
        // The same category, thread, Focus criteria and userInfo a push gets
        // in the notification service extension (`NotificationAlert`).
        content.categoryIdentifier = NotificationAlert.category(
            for: notification.kind, isDirect: payload?.isDirect ?? false)
        content.interruptionLevel =
            NotificationAlert.isActive(notification.kind) ? .active : .passive
        content.threadIdentifier = NotificationAlert.threadIdentifier(
            statusID: payload?.statusID, notificationID: notification.serverID)
        // What a Focus filter's predicate matches: a Focus that keeps the app
        // on one account lets only that account's notifications through.
        content.filterCriteria = session.id.uuidString
        content.userInfo = NotificationAlert.userInfo(
            accountID: session.id, statusID: payload?.statusID,
            notificationID: notification.serverID)
        content.sound = Self.sound(for: notification.kind)
        return content
    }

    /// Somebody talking to you sounds, as it does in the foreground
    /// (`NotificationResponder.presentationOptions`); everything passive —
    /// favourites, boosts, follows — arrives silently.
    nonisolated static func sound(for kind: NotificationKind) -> UNNotificationSound? {
        kind == .mention ? .default : nil
    }

    /// Returns the next digest trigger after now, skipping quiet hours.
    /// If all digest times are in the past today, the first one tomorrow is used.
    private func nextDigestTrigger(
        times: [Int], quietStart: Int?, quietEnd: Int?
    ) -> UNCalendarNotificationTrigger? {
        let cal = Calendar.current
        let now = Date()
        let hour = cal.component(.hour, from: now)
        let minute = cal.component(.minute, from: now)

        guard
            let h = Self.nextDigestHour(
                times: times, quietStart: quietStart, quietEnd: quietEnd,
                hour: hour, minute: minute)
        else { return nil }  // every digest time falls inside quiet hours

        // Build the date for the target hour, today when the hour has not
        // passed and tomorrow when it has.
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        if h < hour || (h == hour && minute > 0) {
            comps.day = (comps.day ?? 1) + 1
        }
        comps.hour = h
        comps.minute = 0
        guard let date = cal.date(from: comps) else { return nil }
        return UNCalendarNotificationTrigger(
            dateMatching: cal.dateComponents([.hour, .minute, .day, .month, .year], from: date),
            repeats: false)
    }

    /// The hour of the next digest, as a pure function of the clock.
    ///
    /// The rule, in the order it decides: the first picked hour still ahead of
    /// now — the same hour counts only while the minute is exactly zero —
    /// otherwise the earliest picked hour, treated as tomorrow. An hour inside
    /// quiet hours is skipped forward, and when every picked hour is quiet the
    /// answer is nil, because quiet hours win over a digest time (docs/08 §8).
    ///
    /// Static and pure, so the rule is testable without a clock or a
    /// notification centre.
    static func nextDigestHour(
        times: [Int], quietStart: Int?, quietEnd: Int?, hour: Int, minute: Int
    ) -> Int? {
        let sorted = times.sorted()
        guard !sorted.isEmpty else { return nil }

        func inQuietHours(_ h: Int) -> Bool {
            guard let start = quietStart, let end = quietEnd else { return false }
            return start > end
                ? h >= start || h < end  // wraps midnight
                : h >= start && h < end
        }

        var h = sorted.first { $0 > hour || ($0 == hour && minute == 0) } ?? sorted[0]

        // Quiet hours can only skip *forward*, so the candidate list is walked
        // in order; the wrap is bounded so a pathological list cannot loop.
        var checked = 0
        while inQuietHours(h), checked < times.count {
            if let idx = sorted.firstIndex(of: h) {
                h = sorted[(idx + 1) % sorted.count]
            }
            checked += 1
        }

        return inQuietHours(h) ? nil : h
    }

    private func title(
        for notification: StoredNotification, payload: NotificationPayload?
    ) -> String {
        let who =
            payload?.title
            ?? String(localized: "Someone", bundle: .module, comment: "Unknown account")
        let others = max(0, notification.groupCount - 1)
        let subject =
            switch others {
            case 0: who
            case 1:
                String(
                    localized: "\(who) and 1 other", bundle: .module,
                    comment: "Grouped notification")
            default:
                String(
                    localized: "\(who) and \(others) others", bundle: .module,
                    comment: "Grouped notification")
            }

        // A follow request, a warning, lost follows, the year in review and
        // an administrator's sign-ups and reports are worded once, for the
        // list, these alerts and a push alike.
        if let special = NotificationSummary.title(
            for: notification.kind, who: subject, year: payload?.year,
            reportTarget: payload?.reportTarget)
        {
            return special
        }

        switch notification.kind {
        case .mention:
            return String(
                localized: "\(subject) mentioned you", bundle: .module,
                comment: "Notification title")
        case .favourite:
            return String(
                localized: "\(subject) favorited your post", bundle: .module,
                comment: "Notification title")
        case .reblog:
            return String(
                localized: "\(subject) boosted your post", bundle: .module,
                comment: "Notification title")
        case .follow:
            return String(
                localized: "\(subject) followed you", bundle: .module, comment: "Notification title"
            )
        case .poll:
            return String(
                localized: "A poll has ended", bundle: .module, comment: "Notification title")
        case .update:
            return String(
                localized: "\(subject) edited a post", bundle: .module,
                comment: "Notification title")
        case .status:
            return String(
                localized: "\(subject) posted", bundle: .module, comment: "Notification title")
        case .storyReaction:
            return String(
                localized: "\(subject) reacted to your short", bundle: .module,
                comment: "Notification title")
        case .storyComment:
            return String(
                localized: "\(subject) replied to your short", bundle: .module,
                comment: "Notification title")
        case .tagged:
            return String(
                localized: "\(subject) tagged you in a photo", bundle: .module,
                comment: "Notification title")
        case .blueskyRepostLiked:
            return String(
                localized: "\(subject) favorited your repost on Bluesky", bundle: .module,
                comment: "Notification title")
        case .blueskyRepostReposted:
            return String(
                localized: "\(subject) reposted your repost on Bluesky",
                bundle: .module, comment: "Notification title")
        case .blueskyVerified:
            return String(
                localized: "Bluesky verified your account", bundle: .module,
                comment: "Notification title")
        case .blueskyUnverified:
            return String(
                localized: "Bluesky no longer verifies your account", bundle: .module,
                comment: "Notification title")
        case .blueskyStarterPackJoined:
            return String(
                localized: "\(subject) joined Bluesky with your starter pack",
                bundle: .module, comment: "Notification title")
        default: return subject
        }
    }

    public func setBadge(_ count: Int) async {
        try? await center.setBadgeCount(count)
    }

    /// Takes down everything of one account's, on screen or still to come —
    /// its scheduled digest — when it signs out.
    func removeAll(for accountID: UUID) async {
        // Outside an app the notification centre does not exist.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        // Neither is `Sendable`, so only identifiers leave the callbacks.
        let delivered: [String] = await withCheckedContinuation { continuation in
            center.getDeliveredNotifications { notifications in
                continuation.resume(
                    returning: notifications.map(\.request)
                        .filter { Self.belongs($0, to: accountID) }.map(\.identifier))
            }
        }
        let pending: [String] = await withCheckedContinuation { continuation in
            center.getPendingNotificationRequests { requests in
                continuation.resume(
                    returning: requests.filter { Self.belongs($0, to: accountID) }
                        .map(\.identifier))
            }
        }
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }

    /// Whether an alert is about this account: by what every alert carries,
    /// raised here or pushed, or by the identifier this app gives its own.
    nonisolated static func belongs(_ request: UNNotificationRequest, to accountID: UUID) -> Bool {
        let id = accountID.uuidString
        return request.content.userInfo[NotificationAlert.accountIDKey] as? String == id
            || request.identifier.hasPrefix(id)
    }
}
