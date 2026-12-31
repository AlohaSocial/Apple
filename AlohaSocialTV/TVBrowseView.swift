// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaStore
import SwiftUI

/// Focus-driven shelves: Continue watching, Following, Local, Everywhere and
/// Trending (docs/09 §5), each paging on as focus nears its end, with a
/// muted preview on the card that holds focus.
struct TVBrowseView: View {
    @Environment(TVModel.self) private var model

    private var feeds: [TVFeedModel] {
        [model.following, model.local, model.everywhere, model.trending]
    }

    var body: some View {
        let nothingResumed = model.continueWatching.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 48) {
                if nothingResumed && feeds.allSatisfy({ $0.failed && $0.items.isEmpty }) {
                    // Every shelf failed: most likely offline. One message for
                    // the screen instead of one per shelf.
                    TVRetryMessage(
                        text: String(
                            localized: "Couldn't load videos. Check the connection.",
                            comment: "tvOS browse failure")
                    ) {
                        await model.reloadShelves()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    if !nothingResumed {
                        TVShelfRow(
                            title: String(localized: "Continue watching", comment: "tvOS shelf"),
                            items: model.continueWatching.compactMap { item in
                                item.status.map { TVPlayback(status: $0, startAt: item.position) }
                            })
                    }
                    TVShelfView(
                        title: String(localized: "Following", comment: "tvOS shelf"),
                        feed: model.following)
                    TVShelfView(
                        title: String(localized: "Local", comment: "tvOS shelf"), feed: model.local)
                    TVShelfView(
                        title: String(localized: "Everywhere", comment: "tvOS shelf"),
                        feed: model.everywhere)
                    TVShelfView(
                        title: String(localized: "Trending", comment: "tvOS shelf"),
                        feed: model.trending)

                    if nothingResumed && feeds.allSatisfy(\.isEmptyAndSettled) {
                        ContentUnavailableView {
                            Text("No videos yet", comment: "tvOS empty browse")
                        } description: {
                            Text(
                                "Videos from people you follow and from across the network appear here.",
                                comment: "tvOS empty browse detail")
                        }
                    }
                }
            }
            .padding(60)
        }
        .task { await model.loadVideoIfNeeded() }
    }
}

/// One paged shelf. Hidden while it has nothing to show; a failure says so
/// quietly in its place, with Try again.
struct TVShelfView: View {
    let title: String
    let feed: TVFeedModel

    var body: some View {
        let allFailed = feed.failed && feed.items.isEmpty
        if feed.items.isEmpty {
            if !feed.hasLoaded || feed.isLoading {
                VStack(alignment: .leading, spacing: 16) {
                    TVShelfTitle(title: title)
                    ProgressView()
                        .frame(height: 236)
                }
            } else if allFailed {
                VStack(alignment: .leading, spacing: 16) {
                    TVShelfTitle(title: title)
                    TVRetryMessage(
                        text: String(
                            localized: "Couldn't load these videos.", comment: "tvOS shelf failure")
                    ) {
                        await feed.retry()
                    }
                }
                .focusSection()
            }
        } else {
            TVShelfRow(
                title: title, items: feed.items.map { TVPlayback(status: $0) },
                onAppear: feed.loadMoreIfNeeded
            ) {
                if feed.failed {
                    Button {
                        Task { await feed.retry() }
                    } label: {
                        Label {
                            Text("Try again", comment: "tvOS retry action")
                        } icon: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .frame(height: 236)
                } else if feed.isLoading {
                    ProgressView()
                        .frame(width: 120, height: 236)
                }
            }
        }
    }
}

struct TVShelfTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

/// A row of cards with a title, and whatever goes after the last card: a
/// spinner while the next page loads, or Try again.
struct TVShelfRow<Trailing: View>: View {
    let title: String
    let items: [TVPlayback]
    var onAppear: (String) -> Void = { _ in }
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TVShelfTitle(title: title)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 32) {
                    ForEach(items, id: \.status.displayed.id) { item in
                        TVCardLink(item: item)
                            .onAppear { onAppear(item.status.displayed.id) }
                    }
                    trailing
                }
                .padding(.vertical, 24)
            }
            // A focused card grows and lifts; clipped to the scroll view, its
            // top and shadow were cut off at the shelf's edge.
            .scrollClipDisabled()
        }
        // Moving down from the far end of a long shelf onto a short one has
        // no card directly below to land on. As a section, the shelf takes
        // the focus anyway and hands it to its nearest card.
        .focusSection()
    }
}

extension TVShelfRow where Trailing == EmptyView {
    init(title: String, items: [TVPlayback]) {
        self.init(title: title, items: items) { EmptyView() }
    }
}

/// A card that opens the player, with like, boost and follow on a long
/// press.
struct TVCardLink: View {
    let item: TVPlayback

    var body: some View {
        NavigationLink(value: item) {
            TVCard(status: item.status)
        }
        .buttonStyle(.card)
        .contextMenu {
            TVPostActions(status: item.status)
        }
    }
}

struct TVCard: View {
    @Environment(TVModel.self) private var model
    @Environment(\.isFocused) private var isFocused
    let status: Status

    static let size = CGSize(width: 420, height: 236)

    var body: some View {
        let post = status.displayed
        let video = TVVideoRules.video(of: status)
        let title = TopShelfSnapshot.title(for: post)
        let author = post.account.bestDisplayName
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                AsyncImage(url: video?.previewURL) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Rectangle().fill(.quaternary)
                }
                if model.previewingID == post.id, let url = model.playableURL(for: status) {
                    TVInlineVideo(url: url, isMuted: true, fills: true)
                        .transition(.opacity)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipped()

            if title != author {
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                    .frame(width: Self.size.width, alignment: .leading)
            }
            Text(author)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: Self.size.width, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            title == author
                ? Text("Video by \(author)", comment: "tvOS card accessibility label")
                : Text("\(title), by \(author)", comment: "tvOS card accessibility label")
        )
        .task(id: isFocused) { await focusChanged() }
        .onDisappear {
            if model.previewingID == post.id { model.previewingID = nil }
        }
    }

    /// After 1.2 s of focus the card starts a muted preview — one card at a
    /// time, since `previewingID` holds one id — and stops as soon as focus
    /// leaves (docs/09 §5). The same moment asks whether the author is
    /// followed, so a long press offers the right Follow.
    private func focusChanged() async {
        let id = status.displayed.id
        guard isFocused else {
            if model.previewingID == id { model.previewingID = nil }
            return
        }
        try? await Task.sleep(for: .milliseconds(1200))
        guard !Task.isCancelled, isFocused else { return }
        if model.previewsAllowed {
            model.previewingID = id
        }
        await model.loadFollowState(of: status.displayed.account)
    }
}

/// Like, boost and follow: everything the TV lets a person do to a post
/// (docs/09 §5). In a card's context menu and on a short.
struct TVPostActions: View {
    @Environment(TVModel.self) private var model
    let status: Status

    var body: some View {
        let account = status.displayed.account
        Button {
            Task { await model.toggleFavourite(status) }
        } label: {
            if model.isFavourited(status) {
                Label {
                    Text("Remove from favorites", comment: "tvOS post action")
                } icon: {
                    Image(systemName: "heart.fill")
                }
            } else {
                Label {
                    Text("Favorite", comment: "tvOS post action")
                } icon: {
                    Image(systemName: "heart")
                }
            }
        }
        if model.canBoost(status) {
            Button {
                Task { await model.toggleBoost(status) }
            } label: {
                Label {
                    if model.isBoosted(status) {
                        Text("Undo boost", comment: "tvOS post action")
                    } else {
                        Text("Boost", comment: "tvOS post action")
                    }
                } icon: {
                    Image(systemName: "arrow.2.squarepath")
                }
            }
        }
        if !model.isOwn(account) {
            Button {
                Task { await model.toggleFollow(account) }
            } label: {
                TVFollowLabel(state: model.followState(of: account), name: account.bestDisplayName)
            }
        }
    }
}

struct TVFollowLabel: View {
    let state: TVFollowState
    let name: String

    var body: some View {
        switch state {
        case .following:
            Label {
                Text("Unfollow \(name)", comment: "tvOS follow action")
            } icon: {
                Image(systemName: "person.badge.minus")
            }
        case .requested:
            Label {
                Text("Withdraw follow request", comment: "tvOS follow action")
            } icon: {
                Image(systemName: "person.badge.clock")
            }
        case .notFollowing, .unknown:
            Label {
                Text("Follow \(name)", comment: "tvOS follow action")
            } icon: {
                Image(systemName: "person.badge.plus")
            }
        }
    }
}

/// A quiet line saying what did not load, and a small Try again.
struct TVRetryMessage: View {
    let text: String
    let retry: () async -> Void

    @State private var isRetrying = false

    var body: some View {
        VStack(spacing: 16) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
            Button {
                Task {
                    isRetrying = true
                    await retry()
                    isRetrying = false
                }
            } label: {
                Text("Try again", comment: "tvOS retry action")
                    .font(.callout)
            }
            .disabled(isRetrying)
        }
        .padding(.vertical, 24)
    }
}

/// The videos of one person or one hashtag, opened from search: a grid that
/// pages on as focus moves down.
struct TVFeedGridView: View {
    @Environment(TVModel.self) private var model
    let route: TVRoute

    @State private var feed: TVFeedModel?

    private let columns = Array(
        repeating: GridItem(.fixed(TVCard.size.width), spacing: 40), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                header
                if let feed {
                    if feed.items.isEmpty {
                        if feed.failed {
                            TVRetryMessage(
                                text: String(
                                    localized: "Couldn't load these videos.",
                                    comment: "tvOS shelf failure")
                            ) {
                                await feed.retry()
                            }
                            .frame(maxWidth: .infinity)
                        } else if feed.isEmptyAndSettled {
                            ContentUnavailableView {
                                Text("No videos", comment: "tvOS empty grid")
                            }
                        } else {
                            ProgressView().frame(maxWidth: .infinity)
                        }
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
                            ForEach(feed.items, id: \.displayed.id) { status in
                                TVCardLink(item: TVPlayback(status: status))
                                    .onAppear { feed.loadMoreIfNeeded(near: status.displayed.id) }
                            }
                        }
                        if feed.failed {
                            TVRetryMessage(
                                text: String(
                                    localized: "Couldn't load more videos.",
                                    comment: "tvOS paging failure")
                            ) {
                                await feed.retry()
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .padding(60)
        }
        .task {
            if feed == nil {
                let made = TVFeedModel(source: source, owner: model)
                feed = made
                await made.loadIfNeeded()
            }
        }
    }

    private var source: TVFeedSource {
        switch route {
        case .account(let account): .account(id: account.id)
        case .hashtag(let name): .hashtag(name)
        }
    }

    @ViewBuilder private var header: some View {
        switch route {
        case .account(let account):
            HStack(spacing: 32) {
                AsyncImage(url: account.avatar) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Circle().fill(.quaternary)
                }
                .frame(width: 96, height: 96)
                .clipShape(.circle)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.bestDisplayName)
                        .font(.title2.weight(.semibold))
                    Text(verbatim: "@\(account.acct)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if !model.isOwn(account) {
                    Button {
                        Task { await model.toggleFollow(account) }
                    } label: {
                        TVFollowLabel(
                            state: model.followState(of: account), name: account.bestDisplayName
                        )
                        .font(.callout)
                    }
                }
            }
            .focusSection()
            .task { await model.loadFollowState(of: account) }
        case .hashtag(let name):
            Text(verbatim: "#\(name)")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }
}
