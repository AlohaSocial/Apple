// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import Charts
import SwiftUI

/// Per-account statistics: what you posted, who answered, when, and in what
/// language — over a window you choose. Everything is counted by your own
/// server; nothing leaves it. The Statistics tab of your own profile, drawn
/// inside the profile's scroll view, as on the web.
public struct StatisticsView: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession

    @State private var statistics: AccountStatistics?
    @State private var days = 90
    @State private var isLoading = true
    @State private var exportURL: URL?
    @State private var isExporting = false
    @State private var errorMessage: String?
    @State private var loadID = UUID()
    @State private var loadedDays: Int?
    /// Pictures and descriptions counted on this device, for a server whose
    /// statistics do not count them.
    @State private var localAltText: AltTextCoverage?

    private static let windows: [(days: Int, title: LocalizedStringResource)] = [
        (30, LocalizedStringResource("30 days", bundle: .module, comment: "Statistics window")),
        (90, LocalizedStringResource("90 days", bundle: .module, comment: "Statistics window")),
        (365, LocalizedStringResource("A year", bundle: .module, comment: "Statistics window")),
        (0, LocalizedStringResource("All time", bundle: .module, comment: "Statistics window")),
    ]

    public init(session: AccountSession) {
        self.session = session
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space5) {
            HStack(spacing: AlohaMetrics.space2) {
                windowPicker
                actionsMenu
            }

            if let errorMessage {
                // Retry reloads the page; an export that failed is tried
                // again from the menu it came from.
                AlohaErrorStrip(
                    message: errorMessage,
                    retry: statistics == nil || loadedDays != days
                        ? { Task { await load() } } : nil)
            }

            if isLoading && (statistics == nil || loadedDays != days) {
                // The shape of the page arriving: a hero block and a grid of
                // tiles. A spinner over a blank space reads as broken, where
                // the shape of the answer reads as working.
                statisticsSkeleton
            } else if let statistics, loadedDays == days {
                hero(statistics)
                engagement(statistics)
                // The one number on the page somebody can act on the same
                // afternoon, so it sits near the top rather than last.
                altText(statistics)
                postsByMonth(statistics)
                engagementByMonth(statistics)
                activity(statistics)
                visibility(statistics)
                consistency(statistics)
                namedCounts(
                    Text("Hashtags", bundle: .module, comment: "Statistics section"),
                    statistics.hashtags,
                    prefix: "#")
                namedCounts(
                    Text("Languages", bundle: .module, comment: "Statistics section"),
                    statistics.languages)
                namedCounts(
                    Text("Sites you link to", bundle: .module, comment: "Statistics section"),
                    statistics.domains
                )
                bestPosts(statistics)
                partners(statistics)
                engagementSources(statistics)
                audience(statistics)
                reach(statistics)
            } else if !isLoading && errorMessage == nil {
                ContentUnavailableView {
                    Text("Nothing to count yet", bundle: .module, comment: "Statistics empty")
                } description: {
                    Text(
                        "Post something and come back.", bundle: .module,
                        comment: "Statistics empty detail")
                }
            }
        }
        .padding(AlohaMetrics.space4)
        .sheet(item: Binding(get: { exportURL.map(ExportFile.init) }, set: { exportURL = $0?.url }))
        { file in
            ExportShareSheet(url: file.url)
        }
        .task(id: days) { await load() }
    }

    /// What the screen's toolbar used to hold; the profile's toolbar is the
    /// profile's, so the actions sit beside the window they count over.
    private var actionsMenu: some View {
        Menu {
            Button {
                Task { await load(fresh: true) }
            } label: {
                Label {
                    Text("Count again", bundle: .module, comment: "Statistics action")
                } icon: {
                    Image(systemName: AlohaSymbol.refresh)
                }
            }
            .disabled(isLoading)
            Button {
                Task { await export() }
            } label: {
                Label {
                    Text("Export as CSV", bundle: .module, comment: "Statistics action")
                } icon: {
                    Image(systemName: AlohaSymbol.share)
                }
            }
            .disabled(isExporting || isLoading)
        } label: {
            Image(systemName: AlohaSymbol.more)
                .frame(minWidth: 44, minHeight: 32)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("More actions", bundle: .module, comment: "Statistics action"))
        .help(Text("More actions", bundle: .module, comment: "Statistics action"))
    }

    // MARK: - Sections

    private var windowPicker: some View {
        Picker(selection: $days) {
            ForEach(Self.windows, id: \.days) { window in
                Text(window.title).tag(window.days)
            }
        } label: {
            Text("Window", bundle: .module, comment: "Statistics window picker")
        }
        .pickerStyle(.segmented)
        .disabled(isExporting)
        .labelsHidden()
    }

    private func hero(_ statistics: AccountStatistics) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            HStack(spacing: AlohaMetrics.space3) {
                AvatarView(account: session.snapshot.asAccount, size: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.snapshot.bestDisplayName).font(AlohaType.name)
                    Text(
                        statistics.account.map { "@\($0.acct)" } ?? session.snapshot.qualifiedHandle
                    )
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.tertiaryLabel)
                }
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)],
                alignment: .leading, spacing: AlohaMetrics.space3
            ) {
                stat(
                    statistics.posts["total"] ?? statistics.posts["count"]
                        ?? Double(statistics.window?.counted ?? 0),
                    Text("Posts", bundle: .module, comment: "Statistics stat"))
                stat(
                    Double(statistics.account?.followers ?? 0),
                    Text("Followers", bundle: .module, comment: "Statistics stat"))
                stat(
                    Double(statistics.account?.following ?? 0),
                    Text("Following", bundle: .module, comment: "Statistics stat"))
            }
            if let window = statistics.window, window.capped {
                Text(
                    "Counted the most recent ^[\(window.counted) post](inflect: true); older ones are left out.",
                    bundle: .module, comment: "Statistics window capped"
                )
                .font(AlohaType.meta)
                .foregroundStyle(palette.secondaryLabel)
            }
        }
        .card(palette)
    }

    private func engagement(_ statistics: AccountStatistics) -> some View {
        let e = statistics.engagement
        let r = statistics.rates
        return VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            Text("Engagement", bundle: .module, comment: "Statistics section").font(
                AlohaType.section)
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 120), spacing: AlohaMetrics.space3)],
                spacing: AlohaMetrics.space3
            ) {
                tile(
                    e["favourites"] ?? e["likes"] ?? 0,
                    Text("Favorites", bundle: .module, comment: "Statistics tile"))
                tile(
                    e["boosts"] ?? e["reblogs"] ?? 0,
                    Text("Boosts", bundle: .module, comment: "Statistics tile"))
                tile(
                    e["replies"] ?? 0, Text("Replies", bundle: .module, comment: "Statistics tile"))
                // Mastodon 4.5's quote posts, counted on Aloha Social since
                // the statistics learned them.
                if let quotes = e["quotes"] {
                    tile(quotes, Text("Quotes", bundle: .module, comment: "Statistics tile"))
                }
                if let reach = e["reach"] {
                    tile(
                        reach, Text("Estimated reach", bundle: .module, comment: "Statistics tile"))
                }
                // `per_follower` is what the server sends, already a percentage.
                if let rate = r["per_follower"] {
                    tile(
                        rate / 100,
                        Text("Per follower", bundle: .module, comment: "Statistics tile"),
                        asPercent: true)
                } else if let rate = r["engagement"] ?? r["engagement_rate"] {
                    tile(
                        rate, Text("Per follower", bundle: .module, comment: "Statistics tile"),
                        asPercent: true)
                }
                if let average = r["average"] ?? r["per_post"] {
                    tile(
                        average, Text("Per post", bundle: .module, comment: "Statistics tile"),
                        fraction: true)
                }
                // Under `rates`, beside the share it is of what was written.
                if let silent = r["silent"] ?? e["silent"] {
                    tile(
                        silent,
                        Text("Posts with no reply", bundle: .module, comment: "Statistics tile"))
                }
            }
        }
        .card(palette)
    }

    @ViewBuilder
    private func postsByMonth(_ statistics: AccountStatistics) -> some View {
        let rows = statistics.byMonth.sorted
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text("Posts by month", bundle: .module, comment: "Statistics section").font(
                    AlohaType.section)
                Chart(rows, id: \.key) { row in
                    BarMark(
                        x: .value(
                            String(localized: "Month", bundle: .module, comment: "Chart axis"),
                            monthLabel(row.key)),
                        y: .value(
                            String(localized: "Posts", bundle: .module, comment: "Chart axis"),
                            row.value)
                    )
                    .foregroundStyle(palette.accent)
                }
                .chartXAxis { AxisMarks { _ in AxisValueLabel().font(.caption2) } }
                .frame(height: 160)
                .accessibilityLabel(
                    Text("Posts by month", bundle: .module, comment: "Statistics section"))
            }
            .card(palette)
        }
    }

    @ViewBuilder
    private func engagementByMonth(_ statistics: AccountStatistics) -> some View {
        let rows = statistics.engagementByMonth.sorted
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text("Engagement by month", bundle: .module, comment: "Statistics section").font(
                    AlohaType.section)
                Chart(rows, id: \.key) { row in
                    LineMark(
                        x: .value(
                            String(localized: "Month", bundle: .module, comment: "Chart axis"),
                            monthLabel(row.key)),
                        y: .value(
                            String(localized: "Engagement", bundle: .module, comment: "Chart axis"),
                            row.value)
                    )
                    .foregroundStyle(palette.favourite)
                    AreaMark(
                        x: .value(
                            String(localized: "Month", bundle: .module, comment: "Chart axis"),
                            monthLabel(row.key)),
                        y: .value(
                            String(localized: "Engagement", bundle: .module, comment: "Chart axis"),
                            row.value)
                    )
                    .foregroundStyle(palette.favourite.opacity(0.12))
                }
                .chartXAxis { AxisMarks { _ in AxisValueLabel().font(.caption2) } }
                .frame(height: 140)
                .accessibilityLabel(
                    Text("Engagement by month", bundle: .module, comment: "Statistics section"))
            }
            .card(palette)
        }
    }

    @ViewBuilder
    private func activity(_ statistics: AccountStatistics) -> some View {
        if let activity = statistics.activity {
            let months = Set(activity.originals.values.keys)
                .union(activity.replies.values.keys).union(activity.boosts.values.keys).sorted()
            if !months.isEmpty {
                VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                    Text(
                        "Posts, replies and boosts", bundle: .module, comment: "Statistics section"
                    ).font(
                        AlohaType.section)
                    Chart {
                        ForEach(months, id: \.self) { month in
                            BarMark(
                                x: .value(
                                    String(
                                        localized: "Month", bundle: .module, comment: "Chart axis"),
                                    monthLabel(month)),
                                y: .value(
                                    String(
                                        localized: "Count", bundle: .module, comment: "Chart axis"),
                                    activity.originals[month] ?? 0)
                            )
                            .foregroundStyle(
                                by: .value(
                                    String(
                                        localized: "Kind", bundle: .module, comment: "Chart series"),
                                    String(
                                        localized: "Posts", bundle: .module,
                                        comment: "Statistics series")
                                ))
                            BarMark(
                                x: .value(
                                    String(
                                        localized: "Month", bundle: .module, comment: "Chart axis"),
                                    monthLabel(month)),
                                y: .value(
                                    String(
                                        localized: "Count", bundle: .module, comment: "Chart axis"),
                                    activity.replies[month] ?? 0)
                            )
                            .foregroundStyle(
                                by: .value(
                                    String(
                                        localized: "Kind", bundle: .module, comment: "Chart series"),
                                    String(
                                        localized: "Replies", bundle: .module,
                                        comment: "Statistics series")))
                            BarMark(
                                x: .value(
                                    String(
                                        localized: "Month", bundle: .module, comment: "Chart axis"),
                                    monthLabel(month)),
                                y: .value(
                                    String(
                                        localized: "Count", bundle: .module, comment: "Chart axis"),
                                    activity.boosts[month] ?? 0)
                            )
                            .foregroundStyle(
                                by: .value(
                                    String(
                                        localized: "Kind", bundle: .module, comment: "Chart series"),
                                    String(
                                        localized: "Boosts", bundle: .module,
                                        comment: "Statistics series")))
                        }
                    }
                    .chartForegroundStyleScale([
                        String(localized: "Posts", bundle: .module, comment: "Statistics series"):
                            palette.accent,
                        String(localized: "Replies", bundle: .module, comment: "Statistics series"):
                            palette.mention,
                        String(localized: "Boosts", bundle: .module, comment: "Statistics series"):
                            palette.boost,
                    ])
                    .chartXAxis { AxisMarks { _ in AxisValueLabel().font(.caption2) } }
                    .frame(height: 170)
                    .accessibilityLabel(
                        Text(
                            "Posts, replies and boosts", bundle: .module,
                            comment: "Statistics section"))
                }
                .card(palette)
            }
        }
    }

    @ViewBuilder
    private func visibility(_ statistics: AccountStatistics) -> some View {
        let rows = statistics.visibility.sorted.filter { $0.value > 0 }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Text("Who could see them", bundle: .module, comment: "Statistics section").font(
                    AlohaType.section)
                let total = rows.reduce(0) { $0 + $1.value }
                ForEach(rows, id: \.key) { row in
                    HStack {
                        visibilityTitle(row.key)
                        Spacer()
                        Text(verbatim: StatisticsNumbers.count(row.value))
                            .fontWeight(.semibold)
                        Text(
                            (total > 0 ? row.value / total : 0),
                            format: .percent.precision(.fractionLength(0))
                        )
                        .foregroundStyle(palette.tertiaryLabel)
                        .frame(minWidth: 44, alignment: .trailing)
                    }
                    .font(.footnote)
                }
            }
            .card(palette)
        }
    }

    @ViewBuilder
    private func consistency(_ statistics: AccountStatistics) -> some View {
        let c = statistics.consistency
        if !c.values.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text("Rhythm", bundle: .module, comment: "Statistics section").font(
                    AlohaType.section)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 120), spacing: AlohaMetrics.space3)],
                    spacing: AlohaMetrics.space3
                ) {
                    if let days = c["active_days"] {
                        tile(
                            days,
                            Text("Days with a post", bundle: .module, comment: "Statistics tile"))
                    }
                    if let streak = c["longest_streak"] ?? c["streak"] {
                        tile(
                            streak,
                            Text("Longest streak", bundle: .module, comment: "Statistics tile"))
                    }
                    if let gap = c["longest_gap"] ?? c["gap"] {
                        tile(
                            gap,
                            Text("Longest quiet spell", bundle: .module, comment: "Statistics tile")
                        )
                    }
                }
            }
            .card(palette)
        }
    }

    @ViewBuilder
    private func namedCounts(_ title: Text, _ rows: [NamedCount], prefix: String = "") -> some View
    {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                title.font(AlohaType.section)
                ForEach(rows.prefix(12)) { row in
                    HStack {
                        Text(prefix + row.name)
                            .lineLimit(1)
                        Spacer()
                        Text(row.count, format: .number)
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                    .font(.footnote)
                }
            }
            .card(palette)
        }
    }

    @ViewBuilder
    private func partners(_ statistics: AccountStatistics) -> some View {
        if let partners = statistics.partners,
            !(partners.inbound.isEmpty && partners.outbound.isEmpty)
        {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text("Conversations", bundle: .module, comment: "Statistics section").font(
                    AlohaType.section)
                if !partners.inbound.isEmpty {
                    partnerList(
                        Text(
                            "Who replies to you", bundle: .module, comment: "Statistics subsection"),
                        partners.inbound)
                }
                if !partners.outbound.isEmpty {
                    partnerList(
                        Text("Who you reply to", bundle: .module, comment: "Statistics subsection"),
                        partners.outbound)
                }
            }
            .card(palette)
        }
    }

    private func partnerList(_ title: Text, _ rows: [ConversationPartner]) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            title.font(.caption.weight(.semibold)).foregroundStyle(palette.secondaryLabel)
            ForEach(rows.prefix(8)) { row in
                HStack {
                    Text(row.account.hasPrefix("@") ? row.account : "@\(row.account)")
                        .lineLimit(1)
                    Spacer()
                    Text(
                        "^[\(row.replies) reply](inflect: true)",
                        bundle: .module, comment: "Statistics partner count"
                    )
                    .foregroundStyle(palette.tertiaryLabel)
                }
                .font(.footnote)
            }
        }
    }

    /// How many of the pictures posted carry a description: the server's
    /// count where it makes one, otherwise one made here from the account's
    /// latest posts — and the card says which.
    @ViewBuilder
    private func altText(_ statistics: AccountStatistics) -> some View {
        if let coverage = AltTextCoverage(statistics: statistics) ?? localAltText,
            let share = coverage.share
        {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text("Photos with a description", bundle: .module, comment: "Statistics section")
                    .font(AlohaType.section)
                HStack(alignment: .firstTextBaseline, spacing: AlohaMetrics.space2) {
                    Text(share, format: .percent.precision(.fractionLength(0)))
                        .font(.title.weight(.bold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                    Text(
                        "^[\(coverage.described) of \(coverage.pictures) photo](inflect: true)",
                        bundle: .module,
                        comment: "Statistics: described pictures out of all pictures"
                    )
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.secondaryLabel)
                }
                ProgressView(value: share)
                    .tint(palette.accent)
                    .accessibilityHidden(true)
                Group {
                    switch coverage.source {
                    case .server:
                        Text(
                            "Counted by your server, photo by photo, over the period above.",
                            bundle: .module,
                            comment: "Statistics: where the alt text figure comes from")
                    case .recentPosts(let count):
                        Text(
                            "Your server doesn't count this, so it was counted on this device from your last ^[\(count) post](inflect: true) with media.",
                            bundle: .module,
                            comment: "Statistics: where the alt text figure comes from")
                    }
                }
                .font(AlohaType.meta)
                .foregroundStyle(palette.secondaryLabel)
            }
            .accessibilityElement(children: .combine)
            .card(palette)
        }
    }

    /// The posts that did best, each with what came back to it — quotes too.
    @ViewBuilder
    private func bestPosts(_ statistics: AccountStatistics) -> some View {
        if !statistics.best.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text("What did best", bundle: .module, comment: "Statistics section").font(
                    AlohaType.section)
                ForEach(statistics.best.prefix(5)) { post in
                    VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                        Text(post.excerpt)
                            .font(.footnote)
                            .lineLimit(2)
                        HStack(spacing: AlohaMetrics.space3) {
                            countLabel(post.likes, symbol: AlohaSymbol.favourite)
                            countLabel(post.boosts, symbol: AlohaSymbol.boost)
                            countLabel(post.replies, symbol: AlohaSymbol.reply)
                            countLabel(post.quotes, symbol: "quote.bubble")
                            Spacer(minLength: 0)
                            if let date = post.publishedAt {
                                Text(date, format: .dateTime.day().month(.abbreviated))
                            }
                        }
                        .font(AlohaType.meta)
                        .foregroundStyle(palette.secondaryLabel)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(
                        Text(
                            "\(post.excerpt). ^[\(post.likes) favorite](inflect: true), ^[\(post.boosts) boost](inflect: true), ^[\(post.replies) reply](inflect: true), ^[\(post.quotes) quote](inflect: true).",
                            bundle: .module, comment: "Statistics best post, read aloud"))
                }
            }
            .card(palette)
        }
    }

    private func countLabel(_ value: Int, symbol: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: symbol)
            Text(value, format: .number)
                .monospacedDigit()
        }
    }

    /// Where the favourites, boosts and replies came from, by server.
    @ViewBuilder
    private func engagementSources(_ statistics: AccountStatistics) -> some View {
        if let sources = statistics.engagementSources, !sources.servers.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Text("Where the answers came from", bundle: .module, comment: "Statistics section")
                    .font(AlohaType.section)
                Text(
                    "\((sources.localShare / 100).formatted(.percent.precision(.fractionLength(0)))) from people on your own server.",
                    bundle: .module,
                    comment: "Statistics engagement sources, share from this server"
                )
                .font(AlohaType.meta)
                .foregroundStyle(palette.secondaryLabel)
                hostRows(sources.servers)
            }
            .card(palette)
        }
    }

    /// Who is listening, and where they are — and who arrived through a
    /// Bluesky starter pack naming the account.
    @ViewBuilder
    private func audience(_ statistics: AccountStatistics) -> some View {
        if let audience = statistics.audience,
            !audience.instances.isEmpty || audience.starterPackJoins > 0
        {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Text("Your followers' servers", bundle: .module, comment: "Statistics section")
                    .font(AlohaType.section)
                if audience.starterPackJoins > 0 {
                    Label {
                        Text(
                            "^[\(audience.starterPackJoins) person](inflect: true) followed you from a Bluesky starter pack.",
                            bundle: .module, comment: "Statistics starter pack joins")
                    } icon: {
                        Image(systemName: "person.3.sequence")
                    }
                    .font(.footnote)
                }
                hostRows(audience.instances)
            }
            .card(palette)
        }
    }

    /// How far the posts went: the servers they were delivered to, and the
    /// networks they also went out on.
    @ViewBuilder
    private func reach(_ statistics: AccountStatistics) -> some View {
        if let reach = statistics.reach, reach.instances > 0 || !reach.networks.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text("How far they went", bundle: .module, comment: "Statistics section").font(
                    AlohaType.section)
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 120), spacing: AlohaMetrics.space3)],
                    spacing: AlohaMetrics.space3
                ) {
                    if reach.instances > 0 {
                        tile(
                            Double(reach.instances),
                            Text(
                                "Servers delivered to", bundle: .module, comment: "Statistics tile")
                        )
                    }
                    ForEach(reach.networks) { network in
                        tile(
                            Double(network.posts),
                            Text(
                                "Posts also on \(networkName(network.network))",
                                bundle: .module,
                                comment: "Statistics tile: posts that also went out on a network"
                            ))
                    }
                }
            }
            .card(palette)
        }
    }

    private func networkName(_ raw: String) -> String {
        switch raw.lowercased() {
        case "bluesky", "atproto":
            String(localized: "Bluesky", bundle: .module, comment: "Network name")
        default: raw.capitalized
        }
    }

    private func hostRows(_ rows: [AccountStatistics.HostCount]) -> some View {
        ForEach(rows.prefix(8)) { row in
            HStack {
                Text(row.host).lineLimit(1)
                Spacer()
                Text(row.count, format: .number)
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            .font(.footnote)
        }
    }

    // MARK: - Pieces

    /// The shape of the page arriving: a hero block, then the tiles' grid.
    private var statisticsSkeleton: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            heroSkeleton
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 100), spacing: AlohaMetrics.space3)],
                spacing: AlohaMetrics.space3
            ) {
                ForEach(0..<6, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                        .fill(palette.surfaceRaised)
                        .frame(height: 64)
                }
            }
        }
        .accessibilityLabel(
            Text("Loading statistics", bundle: .module, comment: "Statistics loading"))
    }

    private var heroSkeleton: some View {
        HStack(spacing: AlohaMetrics.space3) {
            Circle()
                .fill(palette.surfaceRaised)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(palette.surfaceRaised)
                    .frame(width: 140, height: 14)
                RoundedRectangle(cornerRadius: 4)
                    .fill(palette.surfaceRaised)
                    .frame(width: 96, height: 10)
            }
            Spacer(minLength: 0)
            HStack(spacing: AlohaMetrics.space3) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(palette.surfaceRaised)
                        .frame(width: 56, height: 20)
                }
            }
        }
    }

    private func stat(_ value: Double, _ label: Text) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: StatisticsNumbers.count(value, compact: true))
                .fontWeight(.semibold)
                .fontDesign(.rounded)
                // Tabular digits, so a row of hero numbers aligns instead of
                // jittering as the values change.
                .monospacedDigit()
            label.foregroundStyle(palette.secondaryLabel)
        }
        .font(.footnote)
    }

    private func tile(
        _ value: Double, _ label: Text, asPercent: Bool = false, fraction: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if asPercent {
                    Text(
                        value > 1 ? value / 100 : value,
                        format: .percent.precision(.fractionLength(1)))
                } else if fraction {
                    Text(value, format: .number.precision(.fractionLength(1)))
                } else {
                    Text(verbatim: StatisticsNumbers.count(value, compact: true))
                }
            }
            .font(.title3.weight(.bold))
            .fontDesign(.rounded)
            // Tabular digits across the whole grid: without it the columns of
            // numbers are ragged and a two-digit and a five-digit count sit on
            // different baselines.
            .monospacedDigit()
            label
                .font(AlohaType.meta)
                .foregroundStyle(palette.secondaryLabel)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AlohaMetrics.space3)
        .background(
            palette.background,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous))
    }

    /// "2026-03" → "Mar 26". Anything else is shown as it came.
    private func monthLabel(_ key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count >= 2, let year = Int(parts[0]), let month = Int(parts[1]),
            let date = Calendar.current.date(from: DateComponents(year: year, month: month, day: 1))
        else { return key }
        return date.formatted(.dateTime.month(.abbreviated).year(.twoDigits))
    }

    private func visibilityTitle(_ key: String) -> Text {
        switch key {
        case "public": Text("Public", bundle: .module, comment: "Visibility")
        case "unlisted": Text("Unlisted", bundle: .module, comment: "Visibility")
        case "private", "followers": Text("Followers", bundle: .module, comment: "Visibility")
        case "direct": Text("Direct message", bundle: .module, comment: "Visibility")
        default: Text(verbatim: key)
        }
    }

    // MARK: - Data

    private func load(fresh: Bool = false) async {
        let request = UUID()
        let requestedDays = days
        loadID = request
        isLoading = true
        errorMessage = nil
        defer { if loadID == request { isLoading = false } }
        do {
            let response = try await session.client.decode(
                AccountStatistics.self,
                from: Endpoint.statistics.overview(days: requestedDays, fresh: fresh)
            )
            guard !Task.isCancelled, loadID == request, days == requestedDays else { return }
            statistics = response
            loadedDays = requestedDays
            errorMessage = nil
            if AltTextCoverage(statistics: response) == nil, localAltText == nil {
                await countAltTextHere()
            }
        } catch {
            guard !Task.isCancelled, loadID == request, days == requestedDays else { return }
            await session.handle(error)
            guard !Task.isCancelled, loadID == request, days == requestedDays else { return }
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Statistics could not be loaded. Please try again.", bundle: .module)
        }
    }

    /// The fallback for a server whose statistics carry no picture count:
    /// the account's own latest posts with media, one page of them. A failure
    /// leaves the card out — it is a hint, not the page.
    private func countAltTextHere() async {
        let accountID = session.snapshot.serverAccountID
        guard !accountID.isEmpty else { return }
        guard
            let posts = try? await session.client.decode(
                LossyArray<Status>.self,
                from: Endpoint.timelines.timeline(
                    .account(id: accountID, includeReplies: true, onlyMedia: true), limit: 40))
        else { return }
        localAltText = AltTextCoverage(posts: posts.elements)
    }

    private func export() async {
        guard !isExporting else { return }
        let requestedDays = days
        isExporting = true
        errorMessage = nil
        defer { isExporting = false }
        do {
            let response = try await session.client.send(
                Endpoint.statistics.export(days: requestedDays))
            guard !Task.isCancelled else { return }
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "aloha-statistics-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            let url = directory.appending(
                path:
                    "social-statistics-\(Date.now.formatted(.iso8601.year().month().day())).csv")
            try response.data.write(to: url, options: .atomic)
            exportURL = url
        } catch {
            guard !Task.isCancelled else { return }
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Statistics could not be exported. Please try again.",
                    bundle: .module)
        }
    }
}

private struct ExportFile: Identifiable {
    let url: URL
    var id: String { url.path() }
}

/// One share button on a sheet: `ShareLink` needs a view to sit in, and a
/// menu item cannot hold one.
private struct ExportShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    let url: URL

    var body: some View {
        VStack(spacing: AlohaMetrics.space4) {
            Image(systemName: "tablecells")
                .font(.largeTitle)
                .accessibilityHidden(true)
            Text(url.lastPathComponent)
                .font(AlohaType.name)
            ShareLink(item: url) {
                Label {
                    Text("Save or share", bundle: .module, comment: "Statistics export action")
                } icon: {
                    Image(systemName: AlohaSymbol.share)
                }
            }
            .buttonStyle(.alohaProminentCompact)
            Button {
                dismiss()
            } label: {
                Text("Done", bundle: .module, comment: "Sheet action")
            }
            .buttonStyle(.bordered)
        }
        .padding(AlohaMetrics.space6)
        .presentationDetents([.medium])
    }
}

extension View {
    fileprivate func card(_ palette: AlohaPalette) -> some View {
        self
            .padding(AlohaMetrics.space4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                palette.surfaceRaised,
                in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
            )
            // A hairline so a card reads as a layer over the scroll rather
            // than as a slightly different colour.
            .overlay(
                RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                    .strokeBorder(palette.separator.opacity(0.5), lineWidth: 0.5))
    }
}
