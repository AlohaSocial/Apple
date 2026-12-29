// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaHTML
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

public struct NotificationsView: View {
    @Environment(\.sharesToolbar) private var sharesToolbar
    @Environment(\.alohaPalette) private var palette
    @Environment(AppEnvironment.self) private var environment

    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    @State private var groups: [NotificationGroup] = []
    @State private var flat: [MastodonNotification] = []
    @State private var accounts: [String: Account] = [:]
    @State private var statuses: [String: Status] = [:]
    @State private var selectedKinds: Set<NotificationKind> = []
    /// Begins in the loading state, so the first paint cannot flash "Nothing
    /// yet" before the request that would say otherwise has been sent.
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var loadID = UUID()
    /// Notification policy (when the server supports it) — carries the count
    /// of filtered requests so we can show it at the top.
    @State private var notificationPolicy: NotificationPolicy?
    /// The notifications marker — the newest notification the reader has
    /// read. It moves to the newest on load (`markAllRead`).
    @State private var caughtUpNotificationID: String?
    /// The marker the divider is drawn at, captured when the list loads.
    /// `caughtUpNotificationID` moves to the newest when the list loads, but
    /// the line stays where the reader left off.
    @State private var caughtUpDisplayID: String?
    /// The reader's filters, in the notifications context: an activity
    /// about a post a hide filter matched is left out, and one a warn filter
    /// matched names the filter instead of quoting the post.
    @State private var verdicts = FilterVerdicts(context: .notifications)
    /// Where the next older page starts (`max_id`), and whether there is one.
    @State private var olderAnchor: String?
    @State private var hasOlder = false
    @State private var isLoadingOlder = false
    /// Set from the start of a load until its first page is on screen: an
    /// older page asked for meanwhile would hang off the list being
    /// replaced, and leave a gap under the new one.
    @State private var isReplacingList = false
    @State private var olderError: String?
    /// The `types[]` the list on screen was loaded with, so an older page
    /// asks for the same activities as the first did.
    @State private var loadedTypes: [String] = []
    /// A screen an activity opens that a `Route` cannot name: "Your year"
    /// on a given year, or one report.
    @State private var destination: ActivityDestination?
    /// The warning or the lost follows an activity explains.
    @State private var sheet: ActivitySheet?
    /// Follow requests answered from the list, by the requester's id.
    @State private var followRequestAnswers: [String: FollowRequestAnswer] = [:]

    public init(session: AccountSession, onAction: @escaping (StatusRowAction) -> Void) {
        self.session = session
        self.onAction = onAction
    }

    public var body: some View {
        List {
            if let errorMessage {
                errorStrip(errorMessage)
            }

            AlohaHint(
                id: "activities-hold",
                symbol: "hand.tap",
                title: Self.hintTitle,
                message: Self.hintMessage
            )
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

            // "Catch me up" when a lot is new, over the whole list only
            // (docs/10 §5).
            if selectedKinds.isEmpty {
                ActivityCatchUpRow(
                    session: session, unreadCount: unreadActivityCount,
                    markerID: caughtUpDisplayID, entries: { catchUpEntries }, onAction: onAction)
            }

            // The notification policy header: a link to the policy screen and,
            // when there are filtered requests, their count.
            if session.capabilities.notificationPolicy {
                Section {
                    NavigationLink(value: Route.notificationPolicy) {
                        HStack(spacing: AlohaMetrics.space3) {
                            headerGlyph("lock.shield")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(
                                    "Activity policy", bundle: .module,
                                    comment: "Notifications header"
                                )
                                .font(.body.weight(.medium))
                                .foregroundStyle(palette.label)
                                Text(
                                    "Decide who can reach you",
                                    bundle: .module,
                                    comment: "Notifications header subtitle"
                                )
                                .font(.footnote)
                                .foregroundStyle(palette.secondaryLabel)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .accessibilityHint(
                        Text(
                            "Opens the activity policy",
                            bundle: .module, comment: "Notifications header hint"))
                    if let summary = notificationPolicy?.summary,
                        summary.pendingRequestsCount > 0
                    {
                        NavigationLink(value: Route.notificationRequests) {
                            HStack(spacing: AlohaMetrics.space3) {
                                headerGlyph("line.3.horizontal.decrease.circle")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        "Filtered activities",
                                        bundle: .module,
                                        comment: "Filtered notifications section"
                                    )
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(palette.label)
                                    Text(
                                        "Held for your review",
                                        bundle: .module,
                                        comment: "Filtered notifications subtitle"
                                    )
                                    .font(.footnote)
                                    .foregroundStyle(palette.secondaryLabel)
                                }
                                Spacer(minLength: 0)
                                Text(verbatim: "\(summary.pendingRequestsCount)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.onAccent)
                                    .padding(.horizontal, AlohaMetrics.space2)
                                    .padding(.vertical, 3)
                                    .background(
                                        palette.accent, in: Capsule())
                            }
                        }
                        .accessibilityLabel(
                            Text(
                                "Filtered activities: \(summary.pendingRequestsCount) waiting",
                                bundle: .module, comment: "Filtered count"))
                    }
                }
            }

            if session.capabilities.groupedNotifications {
                groupedRowsWithMarker
            } else {
                flatRowsWithMarker
            }

            if hasOlder || olderError != nil {
                olderRow
            }

            // A chip asks the server, so an empty answer under one is "none of
            // these", not "nothing yet".
            if !isLoading && errorMessage == nil && groups.isEmpty && flat.isEmpty
                && selectedKinds.isEmpty
            {
                emptyState
            } else if !isLoading && errorMessage == nil && visibleGroups.isEmpty
                && visibleFlat.isEmpty && !hasOlder
            {
                ContentUnavailableView {
                    Text(
                        "No matching activities", bundle: .module,
                        comment: "Notification filter empty state")
                } description: {
                    Text(
                        "Choose another filter to see more activities.",
                        bundle: .module, comment: "Notification filter empty state guidance")
                } actions: {
                    Button(
                        String(
                            localized: "Show all", bundle: .module,
                            comment: "Notification requests bulk action")
                    ) { selectedKinds = [] }
                    .buttonStyle(.bordered)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        // The keyboard walks the activities as it walks posts. Each row is a
        // button that opens on a click, as before; the list draws the
        // selection itself rather than being a selecting `List`, whose
        // click would compete with the button's.
        .statusListNavigation(
            selection: $selectedID, ids: navigableIDs, status: navigableStatus,
            onAction: onAction, open: openActivity, refresh: { await load() },
            isNativeList: false, rowsAreButtons: true
        )
        .alohaGround(palette)
        #if os(macOS)
            .toolbarFilter(
                Text("Filter", bundle: .module, comment: "Notification filter picker"),
                selection: singleKind, options: Self.kindOptions)
        #else
            // The kind filter sits in the toolbar, where a system app keeps
            // it, instead of a strip of pills floating over the list. The
            // list then scrolls under the bar the way every other screen's
            // does, with the scroll-edge effect keeping the menu legible.
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { filterMenu }
            }
        #endif
        .overlay {
            if isLoading && groups.isEmpty && flat.isEmpty {
                SkeletonListRow(person: 4)
            }
        }
        .navigationTitle(
            sharesToolbar
                ? Text("My Feed", bundle: .module, comment: "Timeline source")
                : Text("Activities", bundle: .module, comment: "Screen title")
        )
        .alohaRefreshable { await load() }
        .task { await load() }
        // The chips ask the server (`types[]`), so the older mentions are
        // reachable too; what is on screen narrows at once meanwhile.
        .onChange(of: selectedKinds) { _, _ in
            Task { await load() }
        }
        .onStatusesRemoved(for: session) { removal in
            withAnimation {
                flat.removeAll { Self.isRemoved($0, by: removal) }
                groups.removeAll { Self.isRemoved($0, statuses: statuses, by: removal) }
            }
        }
        // A conversation just muted offers to unmute it.
        .onStatusUpdated(for: session) { updated in
            for (id, status) in statuses where status.displayed.id == updated.id {
                statuses[id] = status.following(updated)
            }
            for index in flat.indices where flat[index].status?.displayed.id == updated.id {
                flat[index].status = flat[index].status?.following(updated)
            }
        }
        .navigationDestination(item: $destination) { destination in
            switch destination {
            case .annualReport(let year):
                AnnualReportView(session: session, year: year, onAction: onAction)
            case .moderationReport(let id):
                ModerationReportView(reportID: id, session: session, onAction: onAction)
            case .moderationReports:
                ModerationReportsView(session: session, onAction: onAction)
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .moderationWarning(let warning):
                ModerationWarningSheet(
                    warning: warning,
                    appealURL: ModerationWarningSheet.appealURL(
                        for: warning, host: session.snapshot.instanceHost,
                        softwareName: session.capabilities.softwareName))
            case .severedRelationships(let event):
                SeveredRelationshipsSheet(event: event)
            }
        }
    }

    /// An activity goes with its post, and with the person a block or mute
    /// was for: "Bob mentioned you" from somebody just blocked is them still
    /// reaching the reader.
    nonisolated static func isRemoved(
        _ notification: MastodonNotification, by removal: TimelineStatusRemoval
    ) -> Bool {
        if let status = notification.status, removal.removes(status) { return true }
        return removal.authorID == notification.account.id
    }

    /// A group goes with its post, or when everybody it names is the person
    /// blocked; a group with others in it stays, since they still did it.
    nonisolated static func isRemoved(
        _ group: NotificationGroup, statuses: [String: Status],
        by removal: TimelineStatusRemoval
    ) -> Bool {
        if let id = group.statusID {
            if removal.statusIDs.contains(id) { return true }
            if let status = statuses[id], removal.removes(status) { return true }
        }
        guard let authorID = removal.authorID, !group.sampleAccountIDs.isEmpty else {
            return false
        }
        return group.sampleAccountIDs.allSatisfy { $0 == authorID }
    }

    /// The selected activity (`statusListNavigation`).
    @State private var selectedID: String?

    private var navigableIDs: [String] {
        session.capabilities.groupedNotifications
            ? visibleGroups.map(\.id) : visibleFlat.map(\.id)
    }

    /// The post an activity is about, which the post keys act on.
    private func navigableStatus(_ id: String) -> Status? {
        if session.capabilities.groupedNotifications {
            return visibleGroups.first { $0.id == id }?.statusID.flatMap { statuses[$0] }
        }
        return visibleFlat.first { $0.id == id }?.status
    }

    /// What a click on the activity does: its post, or else who it is from
    /// — or, for an activity about no post, what it is about.
    private func openActivity(_ id: String) {
        if session.capabilities.groupedNotifications,
            let group = visibleGroups.first(where: { $0.id == id })
        {
            open(target(for: group))
        } else if let notification = visibleFlat.first(where: { $0.id == id }) {
            open(target(for: notification))
        }
    }

    private func target(for group: NotificationGroup) -> ActivityTarget {
        ActivityTarget.resolve(
            kind: group.type, status: group.statusID.flatMap { statuses[$0] },
            account: group.sampleAccountIDs.first.flatMap { accounts[$0] },
            details: group.details)
    }

    private func target(for notification: MastodonNotification) -> ActivityTarget {
        ActivityTarget.resolve(
            kind: notification.type, status: notification.status,
            account: notification.account, details: notification.details)
    }

    private func open(_ target: ActivityTarget) {
        switch target {
        case .status(let status): onAction(.open(status))
        case .profile(let account): onAction(.openProfile(account))
        case .annualReport(let year): destination = .annualReport(year: year)
        case .moderationWarning(let warning): sheet = .moderationWarning(warning)
        case .severedRelationships(let event): sheet = .severedRelationships(event)
        case .moderationReport(let id):
            destination = id.map { .moderationReport(id: $0) } ?? .moderationReports
        case .nothing: break
        }
    }

    /// Accept or Decline, straight from the list. The answer shows at once;
    /// a refusal takes it back and says why.
    private func answerFollowRequest(_ account: Account, accept: Bool) async {
        guard followRequestAnswers[account.id] != .sending else { return }
        followRequestAnswers[account.id] = .sending
        let endpoint =
            accept
            ? Endpoint.accounts.authoriseFollowRequest(account.id)
            : Endpoint.accounts.rejectFollowRequest(account.id)
        do {
            _ = try await session.client.send(endpoint)
            followRequestAnswers[account.id] = accept ? .accepted : .declined
        } catch {
            followRequestAnswers[account.id] = nil
            await session.handle(error)
            errorMessage = LoadFailure.message(for: error)
        }
    }

    private var visibleGroups: [NotificationGroup] {
        groups.filter { group in
            Self.matches(group.type, selected: selectedKinds)
                && group.statusID.flatMap { statuses[$0] }.map { verdicts.isHidden($0) } != true
        }
    }

    /// How many activities sit above the marker the list opened with. Where
    /// the marker is not among the loaded ones, every one newer than it.
    private var unreadActivityCount: Int {
        guard let marker = caughtUpDisplayID else { return 0 }
        if session.capabilities.groupedNotifications {
            let groups = visibleGroups
            return groups.firstIndex { $0.mostRecentNotificationID == marker }
                ?? groups.prefix { SupportStore.isNewer($0.mostRecentNotificationID, than: marker) }
                .count
        }
        let flat = visibleFlat
        return flat.firstIndex { $0.id == marker }
            ?? flat.prefix { SupportStore.isNewer($0.id, than: marker) }.count
    }

    /// The new activities as the catch-up's input, built when it is asked for.
    private var catchUpEntries: [ActivityCatchUpEntry] {
        let count = unreadActivityCount
        if session.capabilities.groupedNotifications {
            return ActivityCatchUpInput.entries(
                groups: Array(visibleGroups.prefix(count)), accounts: accounts,
                statuses: statuses)
        }
        return ActivityCatchUpInput.entries(flat: Array(visibleFlat.prefix(count)))
    }

    private var visibleFlat: [MastodonNotification] {
        flat.filter { notification in
            Self.matches(notification.type, selected: selectedKinds)
                && notification.status.map { verdicts.isHidden($0) } != true
        }
    }

    /// What a notification quotes of its post: the words, or only the
    /// content warning where the post has one — the flat row used to print
    /// the words regardless — or only the filter's name where a warn filter
    /// matched it.
    private func statusPreview(_ status: Status) -> some View {
        Group {
            if let warning = verdicts.warning(for: status) {
                Text(
                    "Filtered: \(warning)", bundle: .module,
                    comment: "Row hidden by a keyword filter"
                )
                .lineLimit(1)
            } else if status.displayed.spoilerText.isEmpty {
                StatusPlainPreview(status: status)
            } else {
                Text(status.displayed.spoilerText).lineLimit(2)
            }
        }
        .font(.caption)
        .foregroundStyle(palette.secondaryLabel)
    }

    /// The flat list — which is what a Nextcloud server serves — with the same
    /// day headings as the grouped one and the optional "caught up" divider.
    /// When the marker notification is in the visible list, a divider is
    /// inserted below it.
    private var flatRowsWithMarker: some View {
        ForEach(flatActivityRows) { row in
            switch row {
            case .day(let date):
                activityDayHeader(date)
            case .item(let notification):
                flatRow(notification)
                    .statusListRow(notification.id, ground: .clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(
                        EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            case .caughtUp(let after):
                caughtUpDivider(after: after)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(
                        EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }
        }
    }

    private var flatActivityRows: [FlatActivityDisplayRow] {
        let notifications = visibleFlat
        let markerID = caughtUpDisplayID
        let markerIndex = markerID.flatMap { id in notifications.firstIndex { $0.id == id } }
        var rows: [FlatActivityDisplayRow] = []
        var day: Date?
        for row in ActivityListRow.rows(
            notifications, dividerAfter: markerIndex, markerID: markerID)
        {
            switch row {
            case .item(let notification):
                let start = Calendar.current.startOfDay(for: notification.createdAt)
                if start != day {
                    rows.append(.day(start))
                    day = start
                }
                rows.append(.item(notification))
            case .caughtUp(let after):
                rows.append(.caughtUp(after))
            }
        }
        return rows
    }

    nonisolated static func matches(
        _ kind: NotificationKind, selected: Set<NotificationKind>
    ) -> Bool {
        selected.isEmpty || selected.contains(kind)
            || (kind == .followRequest && selected.contains(.follow))
    }

    private static var hintTitle: Text {
        #if os(macOS)
            Text(
                "Right-click an activity", bundle: .module,
                comment: "Activities hint title on the Mac")
        #else
            Text("Hold an activity", bundle: .module, comment: "Activities hint title")
        #endif
    }

    private static var hintMessage: Text {
        #if os(macOS)
            Text(
                "Right-click a mention to mute the conversation it belongs to.",
                bundle: .module, comment: "Activities hint on the Mac")
        #else
            Text(
                "Touch and hold a mention to mute the conversation it belongs to.",
                bundle: .module, comment: "Activities hint")
        #endif
    }

    #if os(macOS)
        /// The filter as one choice, for the Mac's toolbar control: all, or
        /// one kind.
        private var singleKind: Binding<NotificationKind?> {
            Binding(
                get: { selectedKinds.count == 1 ? selectedKinds.first : nil },
                set: { kind in selectedKinds = kind.map { [$0] } ?? [] })
        }

        private static var kindOptions: [(value: NotificationKind?, title: String)] {
            [
                (nil, String(localized: "All", bundle: .module, comment: "Notification filter"))
            ] + filterKinds.map { (value: $0.kind, title: $0.title) }
        }
    #endif

    /// The kinds the filter offers, in the order they are shown. Nextcloud
    /// Social's own filters come first, in its order.
    nonisolated static var filterKinds: [(kind: NotificationKind, title: String)] {
        [
            (
                .mention,
                String(localized: "Mentions", bundle: .module, comment: "Notification filter")
            ),
            (
                .favourite,
                String(localized: "Favorites", bundle: .module, comment: "Notification filter")
            ),
            (
                .reblog,
                String(localized: "Boosts", bundle: .module, comment: "Notification filter")
            ),
            (
                .follow,
                String(localized: "Follows", bundle: .module, comment: "Notification filter")
            ),
            (
                .poll,
                String(localized: "Polls", bundle: .module, comment: "Notification filter")
            ),
            (
                .update,
                String(localized: "Edits", bundle: .module, comment: "Notification filter")
            ),
        ]
    }

    /// The filter as a toolbar menu: "All" clears it, each kind toggles its
    /// checkmark. A dot on the glyph says a filter is on, the way a system
    /// list marks itself narrowed.
    private var filterMenu: some View {
        Menu {
            Button {
                selectedKinds = []
            } label: {
                Label {
                    Text("All", bundle: .module, comment: "Notification filter")
                } icon: {
                    if selectedKinds.isEmpty { Image(systemName: "checkmark") }
                }
            }

            Divider()

            ForEach(Self.filterKinds, id: \.kind) { option in
                Button {
                    if selectedKinds.contains(option.kind) {
                        selectedKinds.remove(option.kind)
                    } else {
                        selectedKinds.insert(option.kind)
                    }
                } label: {
                    Label {
                        Text(verbatim: option.title)
                    } icon: {
                        if selectedKinds.contains(option.kind) {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .overlay(alignment: .topTrailing) {
                    if !selectedKinds.isEmpty {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 7, height: 7)
                            .offset(x: 3, y: -3)
                    }
                }
        }
        .accessibilityLabel(
            Text("Filter activities", bundle: .module, comment: "Notification filter menu"))
    }

    /// The small tinted tile that opens the policy rows — the sidebar's
    /// `IconTile` language, sized for a list row.
    private func headerGlyph(_ symbol: String) -> some View {
        let tile = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(palette.accent)
            .frame(width: 30, height: 30)
            .background(tile.fill(palette.accent.opacity(0.15)))
            .overlay(tile.strokeBorder(palette.accent.opacity(0.2), lineWidth: 0.5))
            .accessibilityHidden(true)
    }

    private func errorStrip(_ message: String) -> some View {
        AlohaErrorStrip(
            message: message, style: groups.isEmpty && flat.isEmpty ? .placeholder : .strip,
            retryEnabled: !isLoading
        ) {
            Task { await load() }
        }
        .listRowBackground(palette.background)
        .listRowSeparator(.hidden)
    }

    /// A group renders as one row: "Alice, Bob and 34 others favourited your
    /// post", with a stacked avatar row.
    private func groupRow(_ group: NotificationGroup) -> some View {
        let sample = group.sampleAccountIDs.compactMap { accounts[$0] }
        let status = group.statusID.flatMap { statuses[$0] }
        // A reply is a mention: the API has no separate kind, and both are a
        // message from a person that a conversation can be muted over.
        let canMuteConversation = status != nil && group.type == .mention

        return activityRow(
            kind: group.type, requester: sample.first, target: target(for: group)
        ) {
            activityContent(
                kind: group.type,
                accounts: sample,
                summary: summary(
                    for: group, sample: sample,
                    showsCounts: session.settings.showPopularityCounts),
                detail: NotificationSummary.detail(for: group.type, details: group.details),
                status: status,
                date: group.latestPageNotificationAt
            )
            .contentShape(Rectangle())
            .contextMenu {
                if canMuteConversation, let status {
                    muteConversationButton(status)
                }
            }
        }
    }

    /// The grouped list with day headings in it, so a long list reads as
    /// days rather than one undifferentiated column, and the catch-up
    /// divider below the one the reader had already seen.
    ///
    /// A group is placed below the divider when every notification it contains
    /// is older than the marker: the group's `most_recent_notification_id` is
    /// what the server reports, and the marker names the newest notification
    /// the reader had already seen. Comparing ids directly would be a
    /// lexicographic lie — the ids are opaque — so the comparison is on the
    /// group's own timestamp, and the id only decides whether a group *is* the
    /// marker's.
    private var groupedRowsWithMarker: some View {
        ForEach(activityRows) { row in
            switch row {
            case .day(let date):
                activityDayHeader(date)
            case .item(let group):
                groupRow(group)
                    .statusListRow(group.id, ground: .clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(
                        EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
            case .caughtUp(let after):
                caughtUpDivider(after: after)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(
                        EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            }
        }
    }

    /// Groups in server order, with a heading wherever the day changes.
    private var activityRows: [ActivityDisplayRow] {
        let groups = visibleGroups
        let markerID = caughtUpDisplayID
        let markerIndex = markerID.flatMap { id in
            groups.firstIndex { $0.mostRecentNotificationID == id }
        }
        var rows: [ActivityDisplayRow] = []
        var day: Date?
        for row in ActivityListRow.rows(groups, dividerAfter: markerIndex, markerID: markerID) {
            switch row {
            case .item(let group):
                if let date = group.latestPageNotificationAt {
                    let start = Calendar.current.startOfDay(for: date)
                    if start != day {
                        rows.append(.day(start))
                        day = start
                    }
                }
                rows.append(.item(group))
            case .caughtUp(let after):
                rows.append(.caughtUp(after))
            }
        }
        return rows
    }

    /// "Today" and "Yesterday" first, then the date: a heading is read to
    /// find where a day starts, not to learn a calendar.
    private func activityDayHeader(_ date: Date) -> some View {
        let calendar = Calendar.current
        let title: String
        if calendar.isDateInToday(date) {
            title = String(localized: "Today", bundle: .module, comment: "Activity day heading")
        } else if calendar.isDateInYesterday(date) {
            title = String(localized: "Yesterday", bundle: .module, comment: "Activity day heading")
        } else {
            title = date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        }
        return HStack(spacing: AlohaMetrics.space2) {
            Text(title)
                .font(.caption.weight(.bold))
                .textCase(.uppercase)
                .foregroundStyle(palette.secondaryLabel)
            Rectangle()
                .fill(palette.separator.opacity(0.6))
                .frame(height: 0.5)
        }
        .padding(.top, AlohaMetrics.space4)
        .padding(.bottom, AlohaMetrics.space1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
        .accessibilityIdentifier("activity-day-header")
        .accessibilityAddTraits(.isHeader)
    }

    private func flatRow(_ notification: MastodonNotification) -> some View {
        activityRow(
            kind: notification.type, requester: notification.account,
            target: target(for: notification)
        ) {
            activityContent(
                kind: notification.type,
                accounts: [notification.account],
                summary: summary(for: notification),
                detail: NotificationSummary.detail(
                    for: notification.type, details: notification.details),
                status: notification.status,
                date: notification.createdAt
            )
            .contentShape(Rectangle())
            .contextMenu {
                let canMute =
                    notification.status != nil
                    && notification.type == .mention
                if canMute, let status = notification.status {
                    muteConversationButton(status)
                }
            }
        }
    }

    private func muteConversationButton(_ status: Status) -> some View {
        Button {
            onAction(.muteConversation(status))
        } label: {
            Label {
                if status.displayed.muted {
                    Text("Unmute conversation", bundle: .module, comment: "Status menu item")
                } else {
                    Text("Mute conversation", bundle: .module, comment: "Status menu item")
                }
            } icon: {
                Image(systemName: AlohaSymbol.mute)
            }
        }
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: AlohaSymbol.notifications,
            title: Text("Nothing yet", bundle: .module, comment: "Empty notifications"),
            message: Text(
                "Replies, boosts and likes land here.",
                bundle: .module, comment: "Empty notifications detail")
        )
        .listRowBackground(palette.background)
        .listRowSeparator(.hidden)
    }

    /// An activity as a card of its own, rather than a line in a list.
    ///
    /// The face, what happened, a piece of the post and when: four things
    /// read in one glance, the way a notification is actually understood.
    /// The card is drawn like the rest of the app's surfaces — a raised fill
    /// and a hairline — rather than as a tinted, shadowed tile of its own.
    /// The kind is carried by the badge on the avatar, where it belongs.
    ///
    /// A follow request carries Accept and Decline under it, beside the
    /// button rather than inside it, so a tap on either answers the request
    /// and a tap anywhere else still opens the person.
    @ViewBuilder
    private func activityRow<Content: View>(
        kind: NotificationKind, requester: Account?, target: ActivityTarget,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if kind == .followRequest, let requester {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Button {
                    open(target)
                } label: {
                    content()
                }
                .buttonStyle(.plain)
                FollowRequestButtons(
                    name: requester.bestDisplayName,
                    answer: followRequestAnswers[requester.id]
                ) { accept in
                    Task { await answerFollowRequest(requester, accept: accept) }
                }
                // Under the sentence, not under the faces.
                .padding(.leading, 54 + AlohaMetrics.space3)
            }
            .modifier(ActivityCardChrome(palette: palette))
        } else {
            // The content draws its own card (`isCard`), so the whole card
            // is the button and a long press lifts all of it.
            Button {
                open(target)
            } label: {
                content()
            }
            .buttonStyle(.plain)
        }
    }

    /// Whether an activity's content draws its own card, or sits in one
    /// with the follow request's buttons (`activityRow`).
    private static func drawsOwnCard(_ kind: NotificationKind, requester: Account?) -> Bool {
        kind != .followRequest || requester == nil
    }

    /// The face, what happened, a piece of the post and when.
    private func activityContent(
        kind: NotificationKind,
        accounts: [Account],
        summary: String,
        detail: String? = nil,
        status: Status?,
        date: Date?
    ) -> some View {
        activityContentBody(
            kind: kind, accounts: accounts, summary: summary, detail: detail, status: status,
            date: date
        )
        .modifier(
            ActivityCardChrome(
                palette: palette,
                isEnabled: Self.drawsOwnCard(kind, requester: accounts.first)))
    }

    private func activityContentBody(
        kind: NotificationKind,
        accounts: [Account],
        summary: String,
        detail: String?,
        status: Status?,
        date: Date?
    ) -> some View {
        HStack(alignment: .top, spacing: AlohaMetrics.space3) {
            activityAvatars(accounts, kind: kind)

            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Text(summary)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(palette.label)

                if let status {
                    // The post, marked by a quiet rule rather than dropped in
                    // a second card inside the card: one surface per activity.
                    statusPreview(status)
                        .padding(.vertical, 2)
                        .padding(.leading, AlohaMetrics.space2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(palette.separator.opacity(0.8))
                                .frame(width: 2)
                        }
                } else if let detail {
                    // What the moderator did, how many follows went, or the
                    // reporter's comment.
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryLabel)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let date { activityDate(date) }
            }
        }
    }

    /// Up to three faces, overlapped, with the kind's badge on the corner:
    /// a group announces who and what without spelling out either.
    private func activityAvatars(_ accounts: [Account], kind: NotificationKind) -> some View {
        ZStack(alignment: .bottomTrailing) {
            HStack(spacing: -13) {
                if accounts.isEmpty {
                    Circle()
                        .fill(palette.surfaceRaised)
                        .frame(width: 42, height: 42)
                        .overlay(
                            Image(systemName: symbol(for: kind))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(tint(for: kind))
                        )
                } else {
                    ForEach(Array(accounts.prefix(3).enumerated()), id: \.element.id) {
                        index, account in
                        AvatarView(account: account, size: 42)
                            .overlay(
                                Circle().strokeBorder(palette.surfaceRaised, lineWidth: 2)
                            )
                            .zIndex(Double(3 - index))
                    }
                }
            }
            activityBadge(kind, size: 22)
                .offset(x: 5, y: 5)
        }
        // As wide as the faces it holds. At a fixed 54pt a group of three
        // ran 46pt past its frame, over the sentence beside it.
        .frame(
            width: 54 + CGFloat(max(0, min(accounts.count, 3) - 1)) * 29, height: 48,
            alignment: .bottomLeading)
    }

    /// The kind of activity as a tinted disc: what happened, legible at a
    /// glance before a word of the sentence under it is read.
    private func activityBadge(_ kind: NotificationKind, size: CGFloat = 30) -> some View {
        Image(systemName: symbol(for: kind))
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(tint(for: kind))
            .frame(width: size, height: size)
            .background(tint(for: kind).opacity(0.16), in: Circle())
            .overlay(Circle().strokeBorder(palette.surfaceRaised, lineWidth: 2))
            .accessibilityHidden(true)
    }

    private func activityDate(_ date: Date) -> some View {
        // "5 days ago", not a running count of days and hours: when it
        // happened, said the way a person would, with the moment on hover.
        Text(date, format: .relative(presentation: .named))
            .font(.caption)
            .foregroundStyle(palette.tertiaryLabel)
            .help(Text(date, format: .dateTime.weekday().day().month().year().hour().minute()))
            .accessibilityLabel(Text(date, format: .dateTime.day().month().year().hour().minute()))
    }

    // MARK: - Loading

    /// The first page, for the chips chosen, and what goes with it.
    ///
    /// Only the activities themselves can fail the screen. The policy (for
    /// the filtered-requests count) and the marker (for the divider) are
    /// decoration: a server that refuses either still has a list to show,
    /// and used to show an error in its place.
    private func load() async {
        let requestID = UUID()
        loadID = requestID
        isLoading = true
        defer { if loadID == requestID { isLoading = false } }

        isReplacingList = true
        defer { if loadID == requestID { isReplacingList = false } }

        let selection = selectedKinds
        let types = ActivityPaging.types(
            for: selection, onAlohaSocial: session.capabilities.isNextcloudSocial)
        olderError = nil
        do {
            if session.capabilities.groupedNotifications {
                let page = try await session.client.page(
                    GroupedNotificationsResults.self,
                    from: Endpoint.notifications.grouped(
                        limit: ActivityPaging.groupedLimit, types: types),
                    limit: ActivityPaging.groupedLimit)
                let results = page.value
                await verdicts.prepare(results.statuses, session: session)
                guard !Task.isCancelled, loadID == requestID else { return }
                groups = results.notificationGroups
                accounts = Dictionary(
                    results.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                statuses = Dictionary(
                    results.statuses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                olderAnchor = ActivityPaging.olderAnchor(groups: groups)
                hasOlder = ActivityPaging.mayHaveMore(
                    link: page.link, receivedAny: !results.notificationGroups.isEmpty,
                    previousAnchor: nil, nextAnchor: olderAnchor)
            } else {
                let page = try await session.client.page(
                    LossyArray<MastodonNotification>.self,
                    from: Endpoint.notifications.flat(
                        limit: ActivityPaging.flatLimit, types: types),
                    limit: ActivityPaging.flatLimit)
                let elements = page.value.elements
                await verdicts.prepare(elements.compactMap(\.status), session: session)
                guard !Task.isCancelled, loadID == requestID else { return }
                flat = elements
                olderAnchor = ActivityPaging.olderAnchor(flat: flat)
                hasOlder = ActivityPaging.mayHaveMore(
                    link: page.link, receivedAny: !elements.isEmpty,
                    previousAnchor: nil, nextAnchor: olderAnchor)
            }
            loadedTypes = types
            errorMessage = nil
            isReplacingList = false
        } catch {
            guard !Task.isCancelled, loadID == requestID else { return }
            await session.handle(error)
            guard loadID == requestID else { return }
            errorMessage = LoadFailure.message(for: error)
            return
        }

        await loadPolicy(requestID: requestID)
        await loadMarker(requestID: requestID)
        guard !Task.isCancelled, loadID == requestID else { return }
        // Opening the whole list is reading it. A chip's list is not the
        // whole list: its newest is not the newest activity, and marking up
        // to it would say nothing true about the others.
        if selection.isEmpty { await markAllRead() }
    }

    /// The notification policy, when the server has one: its summary carries
    /// the count of filtered requests shown at the top of the list.
    private func loadPolicy(requestID: UUID) async {
        guard session.capabilities.notificationPolicy else { return }
        guard
            let policy = try? await session.client.decode(
                NotificationPolicy.self, from: Endpoint.notifications.policy(v2: true)),
            !Task.isCancelled, loadID == requestID
        else { return }
        notificationPolicy = policy
    }

    /// The "caught up" marker for the notifications timeline. Without it
    /// there is no divider, and `markAllRead` still moves the marker to the
    /// newest — the server never lets it move backwards (docs/08 §7).
    private func loadMarker(requestID: UUID) async {
        guard
            let markers = try? await session.client.decode(
                MarkerSet.self, from: Endpoint.markers.read),
            !Task.isCancelled, loadID == requestID
        else { return }
        caughtUpNotificationID = markers.notifications?.lastReadID
        // The divider belongs where the list opened, not wherever the
        // marker has advanced to by the time a refresh returns.
        if caughtUpDisplayID == nil {
            caughtUpDisplayID = caughtUpNotificationID
        }
    }

    /// The page older than the oldest row on screen, asked for the same
    /// activities as the first. A refresh or a chip starting over meanwhile
    /// wins: this page belongs to a list that is no longer on screen.
    private func loadOlder() async {
        guard hasOlder, !isLoadingOlder, !isReplacingList, let anchor = olderAnchor else {
            return
        }
        let requestID = loadID
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            if session.capabilities.groupedNotifications {
                let page = try await session.client.page(
                    GroupedNotificationsResults.self,
                    from: Endpoint.notifications.grouped(
                        limit: ActivityPaging.groupedLimit, anchor: .olderThan(anchor),
                        types: loadedTypes),
                    limit: ActivityPaging.groupedLimit)
                let results = page.value
                await verdicts.prepare(results.statuses, session: session)
                guard !Task.isCancelled, loadID == requestID else { return }
                groups = ActivityPaging.appending(results.notificationGroups, to: groups)
                for account in results.accounts where accounts[account.id] == nil {
                    accounts[account.id] = account
                }
                for status in results.statuses where statuses[status.id] == nil {
                    statuses[status.id] = status
                }
                let next = ActivityPaging.olderAnchor(groups: groups)
                hasOlder = ActivityPaging.mayHaveMore(
                    link: page.link, receivedAny: !results.notificationGroups.isEmpty,
                    previousAnchor: anchor, nextAnchor: next)
                olderAnchor = next
            } else {
                let page = try await session.client.page(
                    LossyArray<MastodonNotification>.self,
                    from: Endpoint.notifications.flat(
                        limit: ActivityPaging.flatLimit, anchor: .olderThan(anchor),
                        types: loadedTypes),
                    limit: ActivityPaging.flatLimit)
                let elements = page.value.elements
                await verdicts.prepare(elements.compactMap(\.status), session: session)
                guard !Task.isCancelled, loadID == requestID else { return }
                flat = ActivityPaging.appending(elements, to: flat)
                let next = ActivityPaging.olderAnchor(flat: flat)
                hasOlder = ActivityPaging.mayHaveMore(
                    link: page.link, receivedAny: !elements.isEmpty,
                    previousAnchor: anchor, nextAnchor: next)
                olderAnchor = next
            }
            olderError = nil
        } catch {
            guard !Task.isCancelled, loadID == requestID else { return }
            await session.handle(error)
            olderError = LoadFailure.message(for: error)
        }
    }

    /// The end of the list: older activities loading as it comes into view,
    /// or why they did not, with a way to ask again.
    @ViewBuilder
    private var olderRow: some View {
        Group {
            if let olderError {
                AlohaErrorStrip(message: olderError) {
                    self.olderError = nil
                    Task { await loadOlder() }
                }
            } else {
                HStack {
                    Spacer()
                    ProgressView()
                        .accessibilityLabel(
                            Text(
                                "Loading older activities", bundle: .module,
                                comment: "Activities paging"))
                    Spacer()
                }
                .padding(.vertical, AlohaMetrics.space3)
                // Asked again whenever the list under it changes — a new
                // page, a chip, a refresh — so while this row stays in view
                // the pages keep coming, and once it leaves they stop.
                .task(id: "\(loadID)|\(olderAnchor ?? "")|\(isReplacingList)") {
                    await loadOlder()
                }
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    // MARK: - Presentation

    private func symbol(for kind: NotificationKind) -> String {
        switch kind {
        case .mention: AlohaSymbol.reply
        case .reblog: AlohaSymbol.boost
        case .favourite: AlohaSymbol.favouriteFilled
        case .follow: "person.badge.plus"
        case .followRequest: "person.badge.clock"
        case .adminSignUp: "person.crop.circle.badge.plus"
        case .adminReport: "flag"
        case .annualReport: "calendar"
        case .poll: AlohaSymbol.poll
        case .status: AlohaSymbol.notificationsFilled
        case .update: AlohaSymbol.edit
        case .moderationWarning, .severedRelationships: AlohaSymbol.warning
        case .storyReaction: "face.smiling"
        case .storyComment: AlohaSymbol.reply
        case .tagged: "person.crop.rectangle"
        case .blueskyRepostLiked: AlohaSymbol.favouriteFilled
        case .blueskyRepostReposted: AlohaSymbol.boost
        case .blueskyVerified: "checkmark.seal.fill"
        case .blueskyUnverified: "checkmark.seal"
        case .blueskyStarterPackJoined: "person.3"
        default: AlohaSymbol.notifications
        }
    }

    private func tint(for kind: NotificationKind) -> Color {
        switch kind {
        case .reblog, .blueskyRepostReposted: palette.boost
        case .favourite, .blueskyRepostLiked: palette.favourite
        case .moderationWarning, .severedRelationships: palette.destructive
        default: palette.secondaryLabel
        }
    }

    private func summary(
        for group: NotificationGroup, sample: [Account], showsCounts: Bool = true
    )
        -> String
    {
        let name =
            sample.first?.bestDisplayName
            ?? String(
                localized: "Someone", bundle: .module, comment: "Unknown account in a notification")
        let others = max(0, group.notificationsCount - 1)

        let who: String
        switch (others, showsCounts) {
        case (0, _): who = name
        case (1, true):
            who = String(
                localized: "\(name) and 1 other", bundle: .module,
                comment: "Grouped notification participants")
        case (_, true):
            who = String(
                localized: "\(name) and \(others) others",
                bundle: .module, comment: "Grouped notification participants")
        case (_, false):
            // Names stay, the list still opens; only the crowd's size goes.
            who = String(
                localized: "\(name) and others", bundle: .module,
                comment: "Grouped notification participants")
        }

        // A follow request, a warning, lost follows, the year in review and
        // an administrator's sign-ups and reports read the same here as in
        // an alert, a push, the menu bar and on the watch.
        if let special = NotificationSummary.title(
            for: group.type, who: who, details: group.details)
        {
            return special
        }

        switch group.type {
        case .favourite:
            return String(
                localized: "\(who) liked your post", bundle: .module,
                comment: "Notification summary")
        case .reblog:
            return String(
                localized: "\(who) boosted your post", bundle: .module,
                comment: "Notification summary")
        case .follow:
            return String(
                localized: "\(who) followed you", bundle: .module, comment: "Notification summary")
        case .mention:
            return String(
                localized: "\(who) mentioned you", bundle: .module, comment: "Notification summary")
        case .poll:
            return String(
                localized: "A poll has ended", bundle: .module, comment: "Notification summary")
        case .update:
            return String(
                localized: "\(who) edited a post", bundle: .module, comment: "Notification summary")
        case .status:
            return String(
                localized: "\(who) posted", bundle: .module, comment: "Notification summary")
        case .storyReaction:
            return String(
                localized: "\(who) reacted to your short", bundle: .module,
                comment: "Notification summary")
        case .storyComment:
            return String(
                localized: "\(who) replied to your short", bundle: .module,
                comment: "Notification summary")
        case .tagged:
            return String(
                localized: "\(who) tagged you in a photo", bundle: .module,
                comment: "Notification summary")
        case .blueskyRepostLiked:
            return String(
                localized: "\(who) liked your repost on Bluesky", bundle: .module,
                comment: "Notification summary")
        case .blueskyRepostReposted:
            return String(
                localized: "\(who) reposted your repost on Bluesky",
                bundle: .module, comment: "Notification summary")
        case .blueskyVerified:
            return String(
                localized: "Bluesky verified your account", bundle: .module,
                comment: "Notification summary")
        case .blueskyUnverified:
            return String(
                localized: "Bluesky no longer verifies your account",
                bundle: .module, comment: "Notification summary")
        case .blueskyStarterPackJoined:
            return String(
                localized: "\(who) joined Bluesky with your starter pack",
                bundle: .module, comment: "Notification summary")
        default:
            return who
        }
    }

    private func summary(for notification: MastodonNotification) -> String {
        summary(
            for: NotificationGroup(
                groupKey: notification.id, notificationsCount: 1, type: notification.type,
                mostRecentNotificationID: notification.id, details: notification.details),
            sample: [notification.account])
    }

    /// Marks every activity up to the newest one as read.
    ///
    /// The badge on the Activities tab and on the app icon is the server's
    /// `unread_count`: the activities newer than the notifications marker.
    /// Opening the list is reading it, so the marker moves to the newest
    /// activity the list shows, and the badge is asked again at once rather
    /// than at the next poll. The divider stays at `caughtUpDisplayID`.
    /// Older pages loaded after it cannot move either: the newest activity
    /// is always the first page's top.
    ///
    /// This used to advance only when the row below the divider scrolled into
    /// view — which, in a newest-first list, named an *older* activity than
    /// the marker, so the marker never reached the top. Where the server had
    /// no marker yet it did not advance at all. Either way the badge stayed
    /// on while the list showed nothing new.
    private func markAllRead() async {
        let ids =
            session.capabilities.groupedNotifications
            ? groups.map(\.mostRecentNotificationID) : flat.map(\.id)
        guard
            let newest = ids.max(by: { SupportStore.isNewer($1, than: $0) }),
            !Task.isCancelled
        else { return }

        let alreadyRead =
            caughtUpNotificationID.map {
                !SupportStore.isNewer(newest, than: $0)
            } ?? false
        if !alreadyRead {
            caughtUpNotificationID = newest
            do {
                _ = try await session.supportStore.advanceMarker(
                    accountID: session.id, timeline: "notifications", to: newest)
            } catch {}
            let endpoint = Endpoint.markers.write(home: nil, notifications: newest)
            do { _ = try await session.client.send(endpoint) } catch { return }
        }
        // Asked of the server rather than set to zero here: if it still counts
        // something, the badge should go on saying so.
        await environment.sync.poll(session, scope: .notificationsOnly)
    }

    private func caughtUpDivider(after notificationID: String) -> some View {
        HStack(spacing: AlohaMetrics.space2) {
            Rectangle()
                .fill(palette.separator.opacity(0.6))
                .frame(height: 0.5)
            Text("You're caught up", bundle: .module, comment: "Notifications caught up divider")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.secondaryLabel)
                .padding(.horizontal, AlohaMetrics.space2)
                .padding(.vertical, 5)
                .background(palette.surfaceRaised, in: Capsule())
                .fixedSize()
            Rectangle()
                .fill(palette.separator.opacity(0.6))
                .frame(height: 0.5)
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }
}

/// A day heading, a flat notification, or the catch-up divider.
private enum FlatActivityDisplayRow: Identifiable {
    case day(Date)
    case item(MastodonNotification)
    case caughtUp(String)

    var id: String {
        switch self {
        case .day(let date): "flat-day-\(date.timeIntervalSinceReferenceDate)"
        case .item(let notification): "flat-item-\(notification.id)"
        case .caughtUp(let after): "flat-caughtUp-\(after)"
        }
    }
}

/// A day heading, a notification group, or the catch-up divider.
private enum ActivityDisplayRow: Identifiable {
    case day(Date)
    case item(NotificationGroup)
    case caughtUp(String)

    var id: String {
        switch self {
        case .day(let date): "day-\(date.timeIntervalSinceReferenceDate)"
        case .item(let group): "item-\(group.id)"
        case .caughtUp(let after): "caughtUp-\(after)"
        }
    }
}

/// An activity drawn like the rest of the app's surfaces — a raised fill and
/// a hairline — on iOS, and as a plain row on the Mac.
private struct ActivityCardChrome: ViewModifier {
    let palette: AlohaPalette
    var isEnabled = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled { card(content) } else { content }
    }

    private func card(_ content: Content) -> some View {
        content
            #if os(macOS)
                // A row, not a card, on the Mac: a column of activities is a
                // list to run an eye down, and a raised tile around each one
                // made five of them fill a window.
                .padding(.vertical, AlohaMetrics.space2)
                .padding(.horizontal, AlohaMetrics.space2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) {
                    Rectangle()
                    .fill(palette.separator.opacity(0.4))
                    .frame(height: 0.5)
                }
            #else
                .padding(AlohaMetrics.space3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    palette.surfaceRaised,
                    in: RoundedRectangle(
                        cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                )
                // A hairline so the card reads as a layer over the scroll rather than
                // as a slightly different colour — the app's own card language.
                .overlay(
                    RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                        .strokeBorder(palette.separator.opacity(0.5), lineWidth: 0.5)
                )
            #endif
            .contentShape(
                RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous))
    }
}
