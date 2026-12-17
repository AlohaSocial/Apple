// SPDX-License-Identifier: MIT

import Foundation

/// Mastodon's `AccountWarning`: what a moderator did to the reader's own
/// account, carried by a `moderation_warning` notification under
/// `moderation_warning`.
public struct AccountWarning: Codable, Sendable, Hashable, Identifiable {
    @FlexibleID public var id: String
    public var action: Action
    /// The moderator's own words, which may be empty.
    public var text: String
    public var statusIDs: [String]
    public var appeal: Appeal?
    public var createdAt: Date?

    /// Mastodon's `action` values, in its own words.
    public enum Action: String, UnknownPreserving {
        case none
        case disable
        case markStatusesAsSensitive = "mark_statuses_as_sensitive"
        case deleteStatuses = "delete_statuses"
        case sensitive
        case silence
        case suspend
        case unknownCase = "__unknown"

        public static func unknown(_ raw: String) -> Action { .unknownCase }
        public var isUnknown: Bool { self == .unknownCase }
    }

    /// An appeal the reader already sent. Its `state` is `approved`,
    /// `rejected` or `pending`.
    public struct Appeal: Codable, Sendable, Hashable {
        public var text: String
        public var state: String

        public init(text: String = "", state: String = "") {
            self.text = text
            self.state = state
        }

        enum CodingKeys: String, CodingKey { case text, state }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = (try? c.decode(String.self, forKey: .text)) ?? ""
            state = (try? c.decode(String.self, forKey: .state)) ?? ""
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, action, text, appeal
        case statusIDs = "status_ids"
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _id = try c.decode(FlexibleID.self, forKey: .id)
        action = (try? c.decode(Action.self, forKey: .action)) ?? .none
        text = (try? c.decode(String.self, forKey: .text)) ?? ""
        statusIDs =
            (try? c.decode(LossyArray<FlexibleID>.self, forKey: .statusIDs))?.elements.map(
                \.wrappedValue) ?? []
        appeal = try? c.decodeIfPresent(Appeal.self, forKey: .appeal)
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
    }

    public init(
        id: String, action: Action = .none, text: String = "", statusIDs: [String] = [],
        appeal: Appeal? = nil, createdAt: Date? = nil
    ) {
        _id = .init(wrappedValue: id)
        self.action = action
        self.text = text
        self.statusIDs = statusIDs
        self.appeal = appeal
        self.createdAt = createdAt
    }
}

/// Mastodon's `RelationshipSeveranceEvent`: follows the reader lost because a
/// server or an account went away, carried by a `severed_relationships`
/// notification under `event`.
public struct RelationshipSeveranceEvent: Codable, Sendable, Hashable, Identifiable {
    @FlexibleID public var id: String
    public var type: Kind
    /// The list of what was lost has been deleted from the server.
    public var purged: Bool
    /// The domain or the account that was cut off.
    public var targetName: String
    /// Followers the reader lost.
    public var followersCount: Int
    /// Accounts the reader followed and lost.
    public var followingCount: Int
    public var createdAt: Date?

    public enum Kind: String, UnknownPreserving {
        /// A moderator of the reader's server blocked a whole server.
        case domainBlock = "domain_block"
        /// The reader blocked a whole server.
        case userDomainBlock = "user_domain_block"
        /// A moderator suspended an account.
        case accountSuspension = "account_suspension"
        case unknownCase = "__unknown"

        public static func unknown(_ raw: String) -> Kind { .unknownCase }
        public var isUnknown: Bool { self == .unknownCase }
    }

    enum CodingKeys: String, CodingKey {
        case id, type, purged
        case targetName = "target_name"
        case followersCount = "followers_count"
        case followingCount = "following_count"
        case createdAt = "created_at"
    }

    /// Mastodon 4.3's betas sent one total instead of the two counts.
    private enum LegacyKeys: String, CodingKey {
        case relationshipsCount = "relationships_count"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        _id = try c.decode(FlexibleID.self, forKey: .id)
        type = (try? c.decode(Kind.self, forKey: .type)) ?? .unknownCase
        purged = (try? c.decode(LenientBool.self, forKey: .purged).wrappedValue) ?? false
        targetName = (try? c.decode(String.self, forKey: .targetName)) ?? ""
        followersCount = (try? c.decode(LenientInt.self, forKey: .followersCount).wrappedValue) ?? 0
        followingCount = (try? c.decode(LenientInt.self, forKey: .followingCount).wrappedValue) ?? 0
        if followersCount == 0, followingCount == 0,
            let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
            let total = try? legacy.decode(LenientInt.self, forKey: .relationshipsCount)
        {
            followingCount = total.wrappedValue
        }
        createdAt = try? c.decodeIfPresent(Date.self, forKey: .createdAt)
    }

    public init(
        id: String, type: Kind, purged: Bool = false, targetName: String,
        followersCount: Int = 0, followingCount: Int = 0, createdAt: Date? = nil
    ) {
        _id = .init(wrappedValue: id)
        self.type = type
        self.purged = purged
        self.targetName = targetName
        self.followersCount = followersCount
        self.followingCount = followingCount
        self.createdAt = createdAt
    }
}

/// Mastodon's `AnnualReportEvent`: the year an `annual_report` notification
/// says is ready, under `annual_report`.
public struct AnnualReportEvent: Codable, Sendable, Hashable {
    public var year: Int

    enum CodingKeys: String, CodingKey { case year }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        year = (try? c.decode(LenientInt.self, forKey: .year).wrappedValue) ?? 0
    }

    public init(year: Int) {
        self.year = year
    }
}

/// What a notification carries besides who and which post: the report, the
/// warning, the lost follows or the year. One value, so the list, a local
/// alert and a push word these notifications from the same facts.
public struct NotificationDetails: Sendable, Hashable {
    public var report: AdminReport?
    public var event: RelationshipSeveranceEvent?
    public var moderationWarning: AccountWarning?
    public var annualReport: AnnualReportEvent?

    public init(
        report: AdminReport? = nil, event: RelationshipSeveranceEvent? = nil,
        moderationWarning: AccountWarning? = nil, annualReport: AnnualReportEvent? = nil
    ) {
        self.report = report
        self.event = event
        self.moderationWarning = moderationWarning
        self.annualReport = annualReport
    }
}

extension MastodonNotification {
    public var details: NotificationDetails {
        NotificationDetails(
            report: report, event: event, moderationWarning: moderationWarning,
            annualReport: annualReport)
    }
}

extension NotificationGroup {
    public var details: NotificationDetails {
        NotificationDetails(
            report: report, event: event, moderationWarning: moderationWarning,
            annualReport: annualReport)
    }
}

/// The sentences for the notifications that are not "somebody did something
/// to your post": a follow request, a moderator's warning, lost follows, the
/// year in review, and an administrator's sign-ups and reports.
///
/// Here once, in the module every target links, so the Activities list, the
/// app's own alerts, a push the service extension rewrites, the Mac's menu
/// bar and the watch say the same thing. The wording is the Mastodon web
/// app's, which is also Aloha Social's.
public enum NotificationSummary {
    /// The headline, or nil for a kind the caller words itself.
    ///
    /// - Parameter who: the person, or "Alice and 2 others", already formed.
    public static func title(
        for kind: NotificationKind, who: String, details: NotificationDetails = .init()
    ) -> String? {
        title(
            for: kind, who: who, year: details.annualReport?.year,
            reportTarget: details.report?.targetAccount?.bestDisplayName)
    }

    /// The same, from the two facts a stored alert keeps
    /// (`NotificationPayload`) rather than the whole notification.
    public static func title(
        for kind: NotificationKind, who: String, year: Int?, reportTarget: String?
    ) -> String? {
        switch kind {
        case .followRequest:
            return String(
                localized: "\(who) requested to follow you", bundle: .module,
                comment: "Notification summary: a follow request")
        case .annualReport:
            if let year, year > 0 {
                // As text, so the year is not grouped like a number ("2,026").
                let yearText = String(year)
                return String(
                    localized: "Your \(yearText) in review is ready", bundle: .module,
                    comment: "Notification summary: the annual report for a year is ready")
            }
            return String(
                localized: "Your year in review is ready", bundle: .module,
                comment: "Notification summary: the annual report is ready")
        case .moderationWarning:
            return String(
                localized: "You received a moderation warning", bundle: .module,
                comment: "Notification summary: a moderator acted on your account")
        case .severedRelationships:
            return String(
                localized: "Some of your follow relationships were severed", bundle: .module,
                comment: "Notification summary: follows lost to a block or a suspension")
        case .adminSignUp:
            return String(
                localized: "\(who) signed up", bundle: .module,
                comment: "Notification summary for administrators: a new account")
        case .adminReport:
            if let target = reportTarget, !target.isEmpty {
                return String(
                    localized: "\(who) reported \(target)", bundle: .module,
                    comment: "Notification summary for administrators: who reported whom")
            }
            return String(
                localized: "\(who) filed a report", bundle: .module,
                comment: "Notification summary for administrators: a new report")
        default:
            return nil
        }
    }

    /// A second line where the notification has more to say than its
    /// headline: what the moderator did, or how many follows went.
    public static func detail(
        for kind: NotificationKind, details: NotificationDetails
    ) -> String? {
        switch kind {
        case .moderationWarning:
            return details.moderationWarning.map { actionSentence($0.action) }
        case .severedRelationships:
            return details.event.map(severanceSentence)
        case .adminReport:
            guard let comment = details.report?.comment, !comment.isEmpty else { return nil }
            return comment
        default:
            return nil
        }
    }

    /// Mastodon's sentence for each moderation action.
    public static func actionSentence(_ action: AccountWarning.Action) -> String {
        switch action {
        case .disable:
            String(
                localized: "Your account has been disabled.", bundle: .module,
                comment: "Moderation warning action")
        case .markStatusesAsSensitive:
            String(
                localized: "Some of your posts have been marked as sensitive.",
                bundle: .module, comment: "Moderation warning action")
        case .deleteStatuses:
            String(
                localized: "Some of your posts have been removed.", bundle: .module,
                comment: "Moderation warning action")
        case .sensitive:
            String(
                localized: "Your posts will be marked as sensitive from now on.",
                bundle: .module, comment: "Moderation warning action")
        case .silence:
            String(
                localized: "Your account has been limited.", bundle: .module,
                comment: "Moderation warning action")
        case .suspend:
            String(
                localized: "Your account has been suspended.", bundle: .module,
                comment: "Moderation warning action")
        case .none, .unknownCase:
            String(
                localized: "Your account has received a moderation warning.", bundle: .module,
                comment: "Moderation warning action")
        }
    }

    /// What was cut off, by whom, and what it cost the reader.
    public static func severanceSentence(_ event: RelationshipSeveranceEvent) -> String {
        let target = event.targetName
        let followers = event.followersCount
        let following = event.followingCount
        switch event.type {
        case .accountSuspension:
            return String(
                localized:
                    "A moderator suspended \(target). You can no longer receive updates from them or interact with them.",
                bundle: .module, comment: "Severed relationships: an account was suspended")
        case .userDomainBlock:
            return String(
                localized:
                    "You blocked \(target). Followers removed: \(followers). Follows removed: \(following).",
                bundle: .module, comment: "Severed relationships: the reader blocked a server")
        case .domainBlock, .unknownCase:
            return String(
                localized:
                    "A moderator blocked \(target). Followers removed: \(followers). Follows removed: \(following).",
                bundle: .module,
                comment: "Severed relationships: a moderator blocked a server")
        }
    }
}
