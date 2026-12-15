// SPDX-License-Identifier: MIT

import Foundation

/// Client-side evaluation of v2 filters.
///
/// It lives here, beside `Filter`, rather than with the timeline that first
/// needed it: an alert, a widget, Siri and the watch read posts too, and a
/// post a hide filter was written for must not turn up there either. The
/// extensions and the watch link this package and not the UI. Matching
/// keywords needs the post as plain text, which the caller supplies —
/// `AlohaHTML` adds the overload that parses it.
public enum FilterEvaluator {
    public enum Decision: Sendable, Hashable {
        case show
        case warn(title: String)
        case hide
    }

    /// The verdict for one status: the server's own (`status.filtered`)
    /// together with the filters applied locally, hiding winning over
    /// warning wherever either says so.
    ///
    /// `searchableText` is the post's plain text and content warning. It is
    /// asked for only when an active filter has keywords. Keywords are
    /// matched against what the reader sees, never against the HTML —
    /// matching markup made "span" or "href" filter every post with a link,
    /// and `&amp;` stopped "Tom & Jerry" from matching at all.
    public static func decision(
        for status: Status, filters: [Filter], context: FilterContext, now: Date = Date(),
        searchableText: () -> String
    ) -> Decision {
        let target = status.displayed
        var warning: String?

        switch serverDecision(for: status, context: context, now: now) {
        case .hide: return .hide
        case .warn(let title): warning = title
        case .show: break
        }

        let active = filters.filter { !$0.isExpired(at: now) && $0.context.contains(context) }
        guard !active.isEmpty else { return warning.map { .warn(title: $0) } ?? .show }

        let needsText = active.contains { !$0.keywords.isEmpty }
        let haystack = needsText ? searchableText().lowercased() : ""
        let words =
            needsText
            ? Set(
                haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
            : []

        for filter in active {
            let statusMatch = filter.statuses.contains { $0.statusID == target.id }
            let keywordMatch = filter.keywords.contains { keyword in
                let needle = keyword.keyword.lowercased()
                guard !needle.isEmpty else { return false }
                guard keyword.wholeWord else { return haystack.contains(needle) }
                // A whole-word phrase ("tom & jerry") is still a phrase; only
                // a single word can be looked up among the words.
                if needle.contains(where: { !$0.isLetter && !$0.isNumber }) {
                    return haystack.contains(needle)
                }
                return words.contains(needle)
            }

            guard statusMatch || keywordMatch else { continue }
            switch filter.filterAction {
            case .hide: return .hide
            case .warn, .blur, .unknownCase: warning = warning ?? filter.title
            }
        }
        return warning.map { .warn(title: $0) } ?? .show
    }

    /// What the server already decided: Mastodon 4 and Nextcloud Social send
    /// the matching filters with each status, on the status and on what it
    /// boosts. A filter the app has not synced yet still applies — and so
    /// does every filter on the watch, which has no store of synced filters
    /// and reads posts straight from the server.
    public static func serverDecision(
        for status: Status, context: FilterContext, now: Date = Date()
    ) -> Decision {
        let results = (status.filtered ?? []) + (status.reblog?.value.filtered ?? [])
        var warning: String?
        for result in results {
            let filter = result.filter
            guard !filter.isExpired(at: now) else { continue }
            guard filter.context.isEmpty || filter.context.contains(context) else { continue }
            switch filter.filterAction {
            case .hide: return .hide
            case .warn, .blur, .unknownCase: warning = warning ?? filter.title
            }
        }
        return warning.map { .warn(title: $0) } ?? .show
    }

    /// When the next filter stops applying, so cached verdicts can be
    /// dropped exactly then.
    public static func nextExpiry(of filters: [Filter], after now: Date) -> Date? {
        filters.compactMap(\.expiresAt).filter { $0 > now }.min()
    }

    /// What a row says in place of a post a warn filter matched: the
    /// filter's name, as the timeline's collapsed row does.
    public static func filteredLabel(_ title: String) -> String {
        String(
            localized: "Filtered: \(title)", bundle: .module,
            comment: "In place of a post a keyword filter matched; the value is the filter's name")
    }

    /// The one line a surface outside the app's lists — an alert, a widget,
    /// Siri, the watch — shows for a post: nothing when a hide filter covers
    /// it, the filter's name when a warn filter does, the content warning
    /// where the post has one, and otherwise its words (`body`).
    public static func preview(
        of status: Status, decision: Decision, body: (Status) -> String
    ) -> String? {
        switch decision {
        case .hide: return nil
        case .warn(let title): return filteredLabel(title)
        case .show:
            let warning = status.displayed.spoilerText
            return warning.isEmpty ? body(status) : warning
        }
    }
}
