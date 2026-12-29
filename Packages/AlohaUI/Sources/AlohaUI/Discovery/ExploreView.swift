// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// Discover, the way Nextcloud Social lays it out: a switcher across People,
/// Starter packs, Pictures, Videos and Hashtags, with the curated categories
/// as a row of chips above whichever is showing.
///
/// Every Nextcloud-only section is gated on the capability and the screen is
/// still whole with all of them absent: suggestions, trending tags and links
/// are Mastodon's own.
public struct ExploreView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.shellRequest) private var shellRequest
    @Environment(\.alohaMetrics) private var metrics

    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    enum Section: String, CaseIterable, Identifiable {
        case people, packs, pictures, videos, hashtags
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .people: "person.2"
            case .packs: "square.stack.3d.up"
            case .pictures: "photo.on.rectangle"
            case .videos: "play.rectangle"
            case .hashtags: "number"
            }
        }
    }

    @State private var section: Section = .people
    @State private var categories: [DiscoverCategory] = []
    @State private var selectedCategory: DiscoverCategory?

    // People
    @State private var query = ""
    @State private var found: [Account] = []
    @State private var foundElsewhere: DirectorySearchResults = DirectorySearchResults()
    @State private var isSearching = false
    /// A search that did not reach the server is not a search that found
    /// nobody, and the empty state must not say otherwise.
    @State private var searchError: String?
    /// The search the Search key started, so typing again supersedes it.
    @State private var searchTask: Task<Void, Never>?
    @State private var followGraph: FollowGraph?
    /// Remembered per device: somebody who likes the picture keeps it, and
    /// somebody who does not never sees it again.
    @AppStorage("aloha.discover.constellation") private var showsConstellation = false
    @State private var suggestions: [Suggestion] = []
    @State private var popular: [Account] = []
    @State private var directories: [DirectorySource] = []
    /// This instance's own profile directory — the accounts here that chose to
    /// be listed. Separate from `directories`, which is the list of *other*
    /// servers this one will ask about people.
    @State private var directory: [Account] = []
    @State private var directoryOrder: Endpoint.search.DirectoryOrder = .active

    // Hashtags
    @State private var trendingTags: [Tag] = []
    @State private var elsewhereTags: [Tag] = []
    @State private var trendingLinks: [Card] = []
    @State private var followedTags: Set<String> = []
    @State private var period = "1d"

    @State private var isLoading = true
    /// The people and tags fetches are the ones whose failure would otherwise
    /// be drawn as "nobody to suggest" and "nothing trending". Kept apart so
    /// one succeeding cannot clear the other's failure.
    @State private var peopleError: String?
    @State private var trendsError: String?

    public init(session: AccountSession, onAction: @escaping (StatusRowAction) -> Void) {
        self.session = session
        self.onAction = onAction
    }

    private var isNextcloud: Bool { session.capabilities.isNextcloudSocial }

    private var sections: [Section] {
        isNextcloud ? Section.allCases : [.people, .pictures, .videos, .hashtags]
    }

    public var body: some View {
        VStack(spacing: 0) {
            if section == .hashtags && !categories.isEmpty { categoryChips }

            Group {
                switch section {
                case .people: people.readerColumn
                case .packs: StarterPacksView(session: session, onAction: onAction).readerColumn
                case .pictures:
                    DiscoverMediaGrid(session: session, media: .image, onAction: onAction)
                case .videos:
                    DiscoverMediaGrid(session: session, media: .video, onAction: onAction)
                case .hashtags: hashtags.readerColumn
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background)
        .navigationTitle(Text("Discover", bundle: .module, comment: "Screen title"))
        .safeAreaBar(edge: .top, spacing: 0) { switcher }
        .task { await load() }
        .task(id: directoryOrder) { await loadDirectory() }
        .task(id: period) { await loadTrendingTags() }
        .task(id: query) {
            searchTask?.cancel()
            await search()
        }
    }

    // MARK: - Chrome

    private var switcher: some View {
        sectionPicker.adaptiveFilter().frame(maxWidth: .infinity)
            .padding(.horizontal, AlohaMetrics.space3)
            .padding(.vertical, AlohaMetrics.space2)
    }

    private var sectionPicker: some View {
        Picker(selection: $section) {
            ForEach(sections) { option in
                Label {
                    title(for: option)
                } icon: {
                    Image(systemName: option.symbol)
                }
                .labelStyle(.titleAndIcon).tag(option)
            }
        } label: {
            Text("Section", bundle: .module, comment: "Discover section picker")
        }
    }

    private func title(for section: Section) -> Text {
        switch section {
        case .people: Text("People", bundle: .module, comment: "Discover section")
        case .packs: Text("Starter packs", bundle: .module, comment: "Discover section")
        case .pictures: Text("Photos", bundle: .module, comment: "Discover section")
        case .videos: Text("Videos", bundle: .module, comment: "Discover section")
        case .hashtags: Text("Hashtags", bundle: .module, comment: "Discover section")
        }
    }

    /// The curated subjects; picking one lays out its hashtags underneath,
    /// each of which opens the hashtag's timeline.
    private var categoryChips: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            ScrollView(.horizontal) {
                HStack(spacing: AlohaMetrics.space2) {
                    ForEach(categories) { category in
                        let isSelected = selectedCategory?.id == category.id
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                selectedCategory = isSelected ? nil : category
                            }
                        } label: {
                            Text(category.name)
                                .font(.footnote.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? palette.onAccent : palette.label)
                                .padding(.horizontal, AlohaMetrics.space3)
                                .frame(minHeight: 34)
                                .background(
                                    isSelected ? palette.accent : palette.surfaceRaised,
                                    in: Capsule()
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .frame(minHeight: 44)
                        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                    }
                }
                .padding(.horizontal, AlohaMetrics.space3)
            }
            .scrollIndicators(.hidden)

            if let selectedCategory, !selectedCategory.hashtags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: AlohaMetrics.space2) {
                        ForEach(selectedCategory.hashtags, id: \.self) { name in
                            NavigationLink(value: Route.hashtag(name)) {
                                Text(verbatim: "#\(name)")
                                    .font(.footnote)
                                    .foregroundStyle(palette.hashtag)
                                    .padding(.horizontal, AlohaMetrics.space3)
                                    .frame(minHeight: 34)
                                    .background(palette.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(palette.separator))
                            }
                            .buttonStyle(.plain)
                            .frame(minHeight: 44)
                        }
                    }
                    .padding(.horizontal, AlohaMetrics.space3)
                }
                .scrollIndicators(.hidden)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.bottom, AlohaMetrics.space1)
    }

    // MARK: - People

    private var people: some View {
        List {
            if let peopleError {
                errorStrip(peopleError, retry: .people)
            }
            if isSearching {
                ProgressView().frame(maxWidth: .infinity)
            }

            if !query.isEmpty {
                searchResults
            } else {
                if let followGraph, !followGraph.suggestions.isEmpty {
                    SwiftUI.Section {
                        // The same walk, drawn rather than listed. The list
                        // answers "who should I follow"; the constellation
                        // answers "who is around me", which is why the web has
                        // both and why this is a switch rather than a
                        // replacement.
                        if showsConstellation {
                            FollowConstellationView(
                                session: session, suggestions: followGraph.suggestions,
                                onAction: onAction
                            )
                            .listRowInsets(EdgeInsets())
                        }
                        Toggle(isOn: $showsConstellation) {
                            Text(
                                "Draw it as a constellation", bundle: .module,
                                comment: "Discover section option"
                            )
                            .font(.footnote)
                        }
                        ForEach(showsConstellation ? [] : followGraph.suggestions) { suggestion in
                            accountButton(suggestion.account) {
                                if suggestion.count > 0 {
                                    Text(
                                        "^[\(suggestion.count) person](inflect: true) you follow follow them",
                                        bundle: .module, comment: "Follow graph row detail"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(palette.tertiaryLabel)
                                }
                            }
                        }
                    } header: {
                        Text(
                            "Followed by people you follow", bundle: .module,
                            comment: "Discover section")
                    }
                }

                if !suggestions.isEmpty {
                    SwiftUI.Section {
                        ForEach(suggestions) { suggestion in
                            HStack(spacing: 0) {
                                accountButton(suggestion.account) {
                                    if let reason = sourceLabel(suggestion) {
                                        reason
                                            .font(.caption)
                                            .foregroundStyle(palette.tertiaryLabel)
                                    }
                                }
                                Button {
                                    Task { await dismiss(suggestion) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(palette.tertiaryLabel)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(
                                    Text(
                                        "Not interested", bundle: .module,
                                        comment: "Suggestion action"))
                            }
                        }
                    } header: {
                        Text("People to follow", bundle: .module, comment: "Explore section")
                    }
                }

                if session.bluesky.isAvailable {
                    BlueskySuggestionsSection(session: session, onAction: onAction)
                }

                if !popular.isEmpty {
                    SwiftUI.Section {
                        ForEach(popular) { account in
                            accountButton(account) { EmptyView() }
                        }
                    } header: {
                        Text("Popular here", bundle: .module, comment: "Discover section")
                    }
                }

                if !directory.isEmpty {
                    SwiftUI.Section {
                        ForEach(directory) { account in
                            accountButton(account) { EmptyView() }
                        }
                    } header: {
                        HStack {
                            Text("The directory", bundle: .module, comment: "Discover section")
                            Spacer()
                            Picker(selection: $directoryOrder) {
                                Text("Recently active", bundle: .module, comment: "Directory order")
                                    .tag(Endpoint.search.DirectoryOrder.active)
                                Text("Newest here", bundle: .module, comment: "Directory order")
                                    .tag(Endpoint.search.DirectoryOrder.new)
                            } label: {
                                Text("Order", bundle: .module, comment: "Directory order picker")
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .accessibilityLabel(
                                Text("Order", bundle: .module, comment: "Directory order picker")
                            )
                        }
                    } footer: {
                        Text(
                            "Everybody on this server who asked to be listed. Nobody appears here without opting in.",
                            bundle: .module, comment: "Directory explanation")
                    }
                }

                if followGraph?.suggestions.isEmpty ?? true, suggestions.isEmpty,
                    popular.isEmpty, directory.isEmpty
                {
                    if isLoading {
                        SkeletonListRow(person: 5)
                    } else if peopleError == nil {
                        ContentUnavailableView {
                            Label {
                                Text(
                                    "Nobody to suggest yet", bundle: .module,
                                    comment: "Empty Discover people")
                            } icon: {
                                Image(systemName: "person.2")
                            }
                        } description: {
                            Text(
                                "Follow a few people and the server will find more like them.",
                                bundle: .module, comment: "Empty Discover people detail")
                        }
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                    }
                }
            }
        }
        #if os(iOS)
            .listStyle(.insetGrouped)
        #elseif os(macOS)
            .listStyle(.inset)
        #else
            // A discovery screen is content, not settings: plain rows under
            // a prominent header, the way App Store and Music list theirs —
            // not the floating cards of an inset grouped form.
            .listStyle(.plain)
            .headerProminence(.increased)
        #endif
        .searchable(
            text: $query,
            prompt: Text("Search people", bundle: .module, comment: "Discover search field")
        )
        .onSubmit(of: .search) {
            searchTask?.cancel()
            searchTask = Task { await search(resolving: true) }
        }
        .alohaGround(palette)
        // Unavailable on visionOS, where there is no keyboard over the
        // content to dismiss.
        #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
        #endif
    }

    @ViewBuilder
    private var searchResults: some View {
        // Drawn through the debounce as well as the request, so a query never
        // sits on "nothing found" while the answer is still coming.
        if let searchError {
            errorStrip(searchError, retry: .search)
        }

        if isSearching, found.isEmpty, foundElsewhere.accounts.isEmpty {
            SkeletonListRow(person: 4)
        }

        if !found.isEmpty {
            SwiftUI.Section {
                ForEach(found) { account in
                    accountButton(account) { EmptyView() }
                }
            } header: {
                Text("Found", bundle: .module, comment: "Discover search section")
            }
        }

        if isNextcloud, !foundElsewhere.accounts.isEmpty {
            SwiftUI.Section {
                ForEach(foundElsewhere.accounts) { account in
                    accountButton(account) { EmptyView() }
                }
            } header: {
                Text("On other servers", bundle: .module, comment: "Discover search section")
            } footer: {
                let answered = foundElsewhere.sources.filter { $0.error == nil }
                if !answered.isEmpty {
                    Text(
                        "From \(answered.map(\.host).formatted(.list(type: .and))).",
                        bundle: .module,
                        comment: "Discover search footer naming the servers that answered")
                }
            }
        }

        if !isSearching, query.count >= 2, found.isEmpty, foundElsewhere.accounts.isEmpty,
            searchError == nil
        {
            ContentUnavailableView.search(text: query)
                .listRowSeparator(.hidden)
        }
    }

    /// What a failed read was, so the retry runs that read rather than
    /// carrying a closure across a task boundary.
    private enum Retry { case people, trends, search }

    private func errorStrip(_ message: String, retry: Retry) -> some View {
        AlohaErrorStrip(message: message) {
            Task { await perform(retry) }
        }
        .listRowSeparator(.hidden)
    }

    private func perform(_ retry: Retry) async {
        switch retry {
        case .people: await load()
        case .trends: await loadTrendingTags()
        case .search: await search()
        }
    }

    private func accountButton<Detail: View>(
        _ account: Account, @ViewBuilder detail: () -> Detail
    ) -> some View {
        Button {
            onAction(.openProfile(account))
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                AccountRow(account: account, localHost: session.snapshot.instanceHost)
                detail()
                    // Under the avatar and its gap, at whatever size the
                    // density has set the avatar to.
                    .padding(.leading, metrics.avatarSize + AlohaMetrics.space3)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            #if os(macOS)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(palette.surfaceRaised, in: .rect(cornerRadius: 16))
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(account.bestDisplayName))
        #if os(macOS)
            .modifier(DiscoverRowHover())
        #endif
    }

    /// Why the server suggests somebody. Nextcloud Social's own sources say
    /// "colleague"; Mastodon's are staff, past interactions and global.
    private func sourceLabel(_ suggestion: Suggestion) -> Text? {
        let sources = Set((suggestion.sources ?? []) + [suggestion.source].compactMap { $0 })
        if sources.contains(where: { $0.contains("colleague") || $0.contains("nextcloud") }) {
            return Text(
                "Colleague on your Nextcloud", bundle: .module, comment: "Suggestion source")
        }
        if sources.contains("featured") || sources.contains("staff") {
            return Text("Featured by your server", bundle: .module, comment: "Suggestion source")
        }
        if sources.contains("most_followed") || sources.contains("global") {
            return Text("Widely followed", bundle: .module, comment: "Suggestion source")
        }
        if sources.contains("most_interactions") || sources.contains("past_interactions") {
            return Text("You've interacted before", bundle: .module, comment: "Suggestion source")
        }
        if sources.contains("similar_to_recently_followed") {
            return Text(
                "Like people you recently followed", bundle: .module, comment: "Suggestion source")
        }
        return nil
    }

    // MARK: - Hashtags

    private var hashtags: some View {
        List {
            if let trendsError {
                errorStrip(trendsError, retry: .trends)
            }

            if !trendingTags.isEmpty {
                SwiftUI.Section {
                    ForEach(trendingTags) { tag in tagRow(tag) }
                } header: {
                    HStack {
                        Text("Trending hashtags", bundle: .module, comment: "Explore section")
                        Spacer()
                        // Only Nextcloud Social narrows trends by period;
                        // Mastodon ignores the parameter, and a control that
                        // changes nothing is worse than no control.
                        if isNextcloud {
                            Picker(selection: $period) {
                                Text("Hour", bundle: .module, comment: "Trend period").tag("1h")
                                Text("Today", bundle: .module, comment: "Trend period").tag("1d")
                                Text("3 days", bundle: .module, comment: "Trend period").tag("3d")
                                Text("10 days", bundle: .module, comment: "Trend period").tag("10d")
                            } label: {
                                Text("Period", bundle: .module, comment: "Trend period picker")
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .accessibilityLabel(
                                Text(
                                    "Trend period", bundle: .module, comment: "Trend period picker")
                            )
                        }
                    }
                }
            }

            if !elsewhereTags.isEmpty {
                SwiftUI.Section {
                    ForEach(elsewhereTags) { tag in tagRow(tag) }
                } header: {
                    Text("On other servers", bundle: .module, comment: "Discover section")
                }
            }

            if session.bluesky.isAvailable {
                BlueskyTrendsSection(session: session)
            }

            if !trendingLinks.isEmpty {
                SwiftUI.Section {
                    ForEach(Array(trendingLinks.enumerated()), id: \.offset) { _, card in
                        LinkCardView(card: card) { openTrendingLink(card) }
                            .contextMenu {
                                if let url = card.url {
                                    Button {
                                        onAction(.openCard(card))
                                    } label: {
                                        Label {
                                            Text(
                                                "Open link", bundle: .module,
                                                comment: "Trending link action")
                                        } icon: {
                                            Image(systemName: "safari")
                                        }
                                    }
                                    ShareLink(item: url)
                                }
                            }
                            .listRowInsets(
                                EdgeInsets(
                                    top: AlohaMetrics.space2, leading: AlohaMetrics.space4,
                                    bottom: AlohaMetrics.space2, trailing: AlohaMetrics.space4)
                            )
                    }
                } header: {
                    Text("Trending links", bundle: .module, comment: "Explore section")
                }
            }

            if trendingTags.isEmpty && elsewhereTags.isEmpty && trendingLinks.isEmpty {
                if isLoading {
                    SkeletonListRow(person: 4)
                } else if trendsError == nil {
                    ContentUnavailableView {
                        Text("Nothing trending", bundle: .module, comment: "Empty Explore")
                    } description: {
                        Text(
                            "Your server hasn't seen enough activity to rank anything yet.",
                            bundle: .module, comment: "Empty Explore detail")
                    }
                    .listRowSeparator(.hidden)
                }
            }
        }
        #if os(iOS)
            .listStyle(.insetGrouped)
        #elseif os(macOS)
            .listStyle(.inset)
        #else
            .listStyle(.plain)
            .headerProminence(.increased)
        #endif
        .alohaGround(palette)
    }

    /// On Aloha Social a trending link opens the posts sharing it — the
    /// conversation is why it is trending — and the link itself is the first
    /// row there. Elsewhere it opens as a link.
    private func openTrendingLink(_ card: Card) {
        guard session.capabilities.isNextcloudSocial, let url = card.url else {
            onAction(.openCard(card))
            return
        }
        shellRequest(.open(.linkTimeline(url: url, title: card.title)))
    }

    private func tagRow(_ tag: Tag) -> some View {
        HStack(spacing: AlohaMetrics.space2) {
            NavigationLink(value: Route.hashtag(tag.name)) {
                HashtagRow(tag: tag)
            }
            #if os(macOS)
                .modifier(DiscoverRowHover())
            #endif
            HashtagFollowButton(
                isFollowing: followedTags.contains(tag.id),
                name: tag.name
            ) { await toggleFollow(tag) }
        }
    }

    // MARK: - Loading

    private func load() async {
        isLoading = true
        peopleError = nil
        trendsError = nil
        defer { isLoading = false }
        async let categoriesTask: Void = loadCategories()
        async let peopleTask: Void = loadPeople()
        async let restTask: Void = loadTagExtras()
        _ = await (categoriesTask, peopleTask, restTask)
    }

    private func loadCategories() async {
        guard isNextcloud else { return }
        categories =
            (try? await session.client.decode(
                DiscoverCategories.self, from: Endpoint.discovery.categories))?.categories ?? []
    }

    private func loadPeople() async {
        do {
            suggestions = try await session.client.decode(
                LossyArray<Suggestion>.self, from: Endpoint.search.suggestions
            ).elements
        } catch {
            // An empty suggestion list is a real answer; a failed request is
            // not, and must not be drawn as "nobody to suggest yet".
            await session.handle(error)
            peopleError =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "People could not be loaded. Pull down to try again.",
                    bundle: .module, comment: "Discover people load failure")
            return
        }
        peopleError = nil
        guard isNextcloud else { return }
        directories =
            (try? await session.client.decode(
                LossyArray<DirectorySource>.self, from: Endpoint.discovery.directories))?.elements
            ?? []
        popular =
            (try? await session.client.decode(
                LossyArray<Account>.self, from: Endpoint.discovery.popularAccounts()))?.elements
            ?? []
        // The walk asks other servers, so it is only made when the server says
        // there are enough follows for it to be worth the requests.
        let status = try? await session.client.decode(
            FollowGraphStatus.self, from: Endpoint.discovery.followGraphStatus)
        if status?.isWorthwhile ?? false {
            followGraph = try? await session.client.decode(
                FollowGraph.self, from: Endpoint.discovery.followGraph)
        }
    }

    /// The instance's own directory. Public, so it loads signed out too, and
    /// separately from `load()` so changing the order is one request rather
    /// than a whole refresh.
    private func loadDirectory() async {
        directory =
            (try? await session.client.decode(
                LossyArray<Account>.self,
                from: Endpoint.search.directory(order: directoryOrder)))?.elements ?? []
    }

    private func loadTrendingTags() async {
        // Nextcloud Social accepts 1h, 12h, 1d, 3d and 10d; anything else falls
        // back to the default rather than failing.
        do {
            let response = try await session.client.decode(
                LossyArray<Tag>.self,
                from: Endpoint.search.trendingTags(limit: 20, period: period)
            ).elements
            guard !Task.isCancelled else { return }
            trendingTags = response
            trendsError = nil
        } catch {
            guard !Task.isCancelled else { return }
            await session.handle(error)
            trendsError =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Trends could not be loaded. Pull down to try again.",
                    bundle: .module, comment: "Discover trends load failure")
        }
    }

    private func loadTagExtras() async {
        trendingLinks =
            (try? await session.client.decode(
                LossyArray<Card>.self, from: Endpoint.search.trendingLinks(limit: 10)))?.elements
            ?? []
        followedTags = Set(
            ((try? await session.client.decode(
                LossyArray<Tag>.self, from: Endpoint.tags.followed(limit: 50)))?.elements ?? [])
                .map(\.id))
        guard isNextcloud else { return }
        elsewhereTags =
            (try? await session.client.decode(
                DirectoryHashtagResults.self, from: Endpoint.discovery.directoryHashtags()))?
            .hashtags ?? []
    }

    /// Typing searches what this server already holds; the Search key asks
    /// other servers too (`resolve`). Without it an unknown `user@host` is
    /// queued on the server for a lookup, and a later search finds it.
    private func search(resolving: Bool = false) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearching = false
            found = []
            foundElsewhere = DirectorySearchResults()
            searchError = nil
            return
        }
        // The spinner starts with the debounce rather than after it, so a
        // query never sits on an empty result while the answer is coming.
        isSearching = true
        // Only the search still matching what is on screen may put the
        // spinner down; a newer one owns it from here.
        defer {
            if query.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
                isSearching = false
            }
        }
        // Wait for typing to settle before every keystroke becomes a request.
        if !resolving { try? await Task.sleep(for: .milliseconds(300)) }
        guard !Task.isCancelled else { return }
        searchError = nil

        do {
            async let local = session.client.decode(
                SearchResults.self,
                from: Endpoint.search.search(
                    trimmed, type: "accounts", resolve: resolving, limit: 20))
            async let elsewhere: DirectorySearchResults? =
                isNextcloud
                ? try? await session.client.decode(
                    DirectorySearchResults.self, from: Endpoint.discovery.directorySearch(trimmed))
                : nil
            let localResults = try await local
            let elsewhereResults = await elsewhere
            guard !Task.isCancelled else { return }
            found = localResults.accounts
            // Somebody found locally need not appear again from a directory.
            let seen = Set(found.map { $0.acct.lowercased() })
            var remote = elsewhereResults ?? DirectorySearchResults()
            remote.accounts.removeAll { seen.contains($0.acct.lowercased()) }
            foundElsewhere = remote
        } catch {
            guard !Task.isCancelled else { return }
            await session.handle(error)
            guard !Task.isCancelled else { return }
            found = []
            foundElsewhere = DirectorySearchResults()
            searchError =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "The search could not be run.", bundle: .module,
                    comment: "Search failure")
        }
    }

    private func dismiss(_ suggestion: Suggestion) async {
        suggestions.removeAll { $0.id == suggestion.id }
        _ = try? await session.client.send(
            Endpoint.search.dismissSuggestion(suggestion.account.id))
    }

    private func toggleFollow(_ tag: Tag) async {
        let wasFollowing = followedTags.contains(tag.id)
        if wasFollowing { followedTags.remove(tag.id) } else { followedTags.insert(tag.id) }
        do {
            let updated = try await session.client.decode(
                Tag.self,
                from: wasFollowing
                    ? Endpoint.tags.unfollow(tag.name) : Endpoint.tags.follow(tag.name))
            if updated.following == true {
                followedTags.insert(tag.id)
            } else if updated.following == false {
                followedTags.remove(tag.id)
            }
        } catch {
            if wasFollowing { followedTags.insert(tag.id) } else { followedTags.remove(tag.id) }
            await session.handle(error)
        }
    }
}

#if os(macOS)
    /// The Mac's answer to a pointer over a Discover row: the same soft
    /// card a timeline post draws under the pointer (`StatusRow`), so a
    /// person to follow answers the mouse the way a post does. The Mac has
    /// no `hoverEffect`; a plain button in a list lights up nothing.
    private struct DiscoverRowHover: ViewModifier {
        @Environment(\.alohaPalette) private var palette
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isPointerOver = false

        func body(content: Content) -> some View {
            content
                .background {
                    RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                        .fill(palette.label.opacity(isPointerOver ? 0.05 : 0))
                        .padding(.horizontal, -AlohaMetrics.space2)
                }
                .contentShape(Rectangle())
                .onHover { isPointerOver = $0 }
                .animation(reduceMotion ? nil : AlohaMotion.fadeOut, value: isPointerOver)
        }
    }
#endif

/// Follow or unfollow a hashtag from wherever it is listed.
struct HashtagFollowButton: View {
    @Environment(\.alohaPalette) private var palette
    @State private var isWorking = false

    let isFollowing: Bool
    let name: String
    let action: () async -> Void

    var body: some View {
        Button {
            guard !isWorking else { return }
            isWorking = true
            Task {
                await action()
                isWorking = false
            }
        } label: {
            Image(systemName: isFollowing ? "checkmark" : "plus")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(isFollowing ? palette.onAccent : palette.accent)
                .frame(width: 44, height: 44)
                .background {
                    Circle()
                        .fill(isFollowing ? palette.accent : palette.accent.opacity(0.12))
                        .padding(6)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isWorking)
        .accessibilityLabel(
            isFollowing
                ? Text("Unfollow #\(name)", bundle: .module, comment: "Hashtag follow button")
                : Text("Follow #\(name)", bundle: .module, comment: "Hashtag follow button")
        )
        .accessibilityAddTraits(isFollowing ? [.isButton, .isSelected] : .isButton)
    }
}
