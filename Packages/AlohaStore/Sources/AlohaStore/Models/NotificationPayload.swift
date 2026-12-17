// SPDX-License-Identifier: MIT

import AlohaHTML
import AlohaModels
import Foundation

/// What a stored notification carries so a local alert can be written without
/// a second fetch.
///
/// It lives beside `NotificationRecord` rather than in the app's sync layer,
/// because the widget decodes the same bytes and the widget target must not
/// pull in the whole UI module to read five fields.
public struct NotificationPayload: Codable, Sendable, Hashable {
    public var title: String
    public var body: String
    public var avatarURL: URL?
    public var accountHandle: String
    public var statusID: String?
    /// The post's visibility, so a direct message wears the direct-message
    /// category (Reply with no Boost) and its reply stays direct. Optional,
    /// so bytes stored by an older build still decode.
    public var visibility: Visibility?
    /// A hide filter covers the post it is about. The notifications list
    /// leaves such a notification out, so an alert, the mentions widget and
    /// the menu bar leave it out too. Optional, so older bytes still decode.
    public var hiddenByFilter: Bool?
    /// The year an `annual_report` notification is about, so its alert says
    /// which year is ready. Optional, so older bytes still decode.
    public var year: Int?
    /// Who an `admin.report` reported, for "Alice reported Bob".
    public var reportTarget: String?

    /// Whether the post is a direct message.
    public var isDirect: Bool { visibility == .direct }

    /// Whether a hide filter covers the post: nothing of it is announced.
    public var isHiddenByFilter: Bool { hiddenByFilter == true }

    public init(
        title: String, body: String, avatarURL: URL?, accountHandle: String,
        statusID: String?, visibility: Visibility? = nil, hiddenByFilter: Bool? = nil,
        year: Int? = nil, reportTarget: String? = nil
    ) {
        self.title = title
        self.body = body
        self.avatarURL = avatarURL
        self.accountHandle = accountHandle
        self.statusID = statusID
        self.visibility = visibility
        self.hiddenByFilter = hiddenByFilter
        self.year = year
        self.reportTarget = reportTarget
    }

    /// The headline for the kinds that are not about a post — a follow
    /// request, a warning, lost follows, the year in review, a sign-up or a
    /// report — or nil for the rest, which their callers word.
    public func summary(for kind: NotificationKind, who: String) -> String? {
        NotificationSummary.title(for: kind, who: who, year: year, reportTarget: reportTarget)
    }

    /// - Parameter filters: the account's synced filters, read in the
    ///   notifications context with the server's own verdict: a warn filter
    ///   puts its name in place of the post, as the list does, and a hide
    ///   filter marks the notification hidden.
    public static func encode(
        _ notification: MastodonNotification, filters: [Filter] = [], now: Date = Date()
    ) -> Data {
        let preview = Self.preview(notification.status, filters: filters, now: now)
        let payload = NotificationPayload(
            title: notification.account.bestDisplayName,
            body: Self.body(
                preview: preview, kind: notification.type, details: notification.details),
            avatarURL: notification.account.preferredAvatarURL,
            accountHandle: notification.account.acct,
            statusID: notification.status?.id,
            visibility: notification.status?.displayed.visibility,
            hiddenByFilter: preview == nil ? true : nil,
            year: notification.annualReport?.year,
            reportTarget: notification.report?.targetAccount?.bestDisplayName)
        return (try? AlohaJSON.encoder.encode(payload)) ?? Data()
    }

    public static func encode(
        group: NotificationGroup, results: GroupedNotificationsResults, filters: [Filter] = [],
        now: Date = Date()
    ) -> Data {
        let first = group.sampleAccountIDs.compactMap { results.account(id: $0) }.first
        let status = group.statusID.flatMap { results.status(id: $0) }
        let preview = Self.preview(status, filters: filters, now: now)
        let payload = NotificationPayload(
            title: first?.bestDisplayName ?? "",
            body: Self.body(preview: preview, kind: group.type, details: group.details),
            avatarURL: first?.preferredAvatarURL,
            accountHandle: first?.acct ?? "",
            statusID: group.statusID,
            visibility: status?.displayed.visibility,
            hiddenByFilter: preview == nil ? true : nil,
            year: group.annualReport?.year,
            reportTarget: group.report?.targetAccount?.bestDisplayName)
        return (try? AlohaJSON.encoder.encode(payload)) ?? Data()
    }

    /// The post's line, or — for a notification about no post — what the
    /// moderator did or how many follows went (`NotificationSummary.detail`).
    private static func body(
        preview: String?, kind: NotificationKind, details: NotificationDetails
    ) -> String {
        guard let preview else { return "" }
        guard preview.isEmpty else { return preview }
        return NotificationSummary.detail(for: kind, details: details) ?? ""
    }

    public static func decode(_ data: Data) -> NotificationPayload? {
        try? AlohaJSON.decoder.decode(NotificationPayload.self, from: data)
    }

    /// The post's line, or nil when a hide filter covers it. Keyword
    /// filters parse the post only when one exists, which keeps the
    /// notification service extension's few megabytes for the alert.
    private static func preview(_ status: Status?, filters: [Filter], now: Date) -> String? {
        guard let status else { return "" }
        let decision = FilterEvaluator.decision(
            for: status, filters: filters, context: .notifications, now: now)
        return FilterEvaluator.preview(of: status, decision: decision) { status in
            status.displayed.content
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
