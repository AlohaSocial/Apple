// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

// A single native List can reuse rows across sections. The server may
// assign the same string ID to a list, a suggested account and a tag.
extension Tag {
    var highlightRoute: Route { .hashtag(name) }
}

extension Suggestion {
    var highlightRoute: Route { .profile(accountID: account.id) }
}

extension AccountList {
    var highlightRoute: Route { .timeline(TimelineKey(mode: .home, source: .list(id: id))) }
}

/// What is going on around the feed, beside it: the hashtags trending on
/// the server, people it suggests, and the reader's own lists.
///
/// An option, off until asked for (`MacOptions.contextColumnKey`), with a
/// button in the toolbar to show and hide it: a wide window has the room,
/// and a reader who wants only their timeline should have only that.
struct ContextColumn: View {
    @Environment(\.alohaPalette) private var palette

    let session: AccountSession
    let onOpen: (Route) -> Void

    @State private var tags: [Tag] = []
    @State private var suggestions: [Suggestion] = []
    @Environment(\.sidebarSources) private var sources
    private var lists: [AccountList] { sources.lists }
    @State private var hasLoaded = false

    var body: some View {
        List {
            if !tags.isEmpty {
                Section {
                    ForEach(tags.prefix(8), id: \.highlightRoute) { tag in
                        row(symbol: "number", title: tag.name) {
                            onOpen(tag.highlightRoute)
                        }
                    }
                } header: {
                    Text("Trending", bundle: .module, comment: "Context column section")
                }
            }
            if !suggestions.isEmpty {
                Section {
                    ForEach(suggestions.prefix(5), id: \.highlightRoute) { suggestion in
                        Button {
                            onOpen(suggestion.highlightRoute)
                        } label: {
                            HStack(spacing: AlohaMetrics.space2) {
                                AvatarView(account: suggestion.account, size: 30)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: suggestion.account.bestDisplayName)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text(verbatim: "@" + suggestion.account.acct)
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryLabel)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: rowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(
                        "People to follow", bundle: .module,
                        comment: "Context column section")
                }
            }
            if !lists.isEmpty {
                Section {
                    ForEach(lists.prefix(8), id: \.highlightRoute) { list in
                        row(symbol: AlohaSymbol.list, title: list.title) {
                            onOpen(list.highlightRoute)
                        }
                    }
                } header: {
                    Text("Your lists", bundle: .module, comment: "Context column section")
                }
            }
            if hasLoaded && tags.isEmpty && suggestions.isEmpty && lists.isEmpty {
                Text(
                    "Nothing is trending on this server yet.",
                    bundle: .module, comment: "Context column empty state"
                )
                .font(.callout)
                .foregroundStyle(palette.secondaryLabel)
            }
        }
        #if os(macOS)
            .listStyle(.inset)
        #else
            .listStyle(.insetGrouped)
        #endif
        .scrollContentBackground(.hidden)
        .overlay {
            if !hasLoaded { ProgressView() }
        }
        .task(id: session.id) { await load() }
        .refreshable { await load() }
    }

    private var rowHeight: CGFloat {
        #if os(macOS)
            26
        #else
            AlohaMetrics.tapTargetMin
        #endif
    }

    private func row(symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: AlohaMetrics.space2) {
                Image(systemName: symbol)
                    .foregroundStyle(palette.accent)
                    .frame(width: 18)
                Text(verbatim: title)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Each of the three is its own request and its own failure: a server
    /// without trends still has lists.
    private func load() async {
        async let trending = try? session.client.decode(
            LossyArray<Tag>.self, from: Endpoint.search.trendingTags(limit: 8))
        async let suggested = try? session.client.decode(
            LossyArray<Suggestion>.self, from: Endpoint.search.suggestions)
        let results = await (trending, suggested)
        guard !Task.isCancelled else { return }
        tags = results.0?.elements ?? []
        suggestions = results.1?.elements ?? []
        hasLoaded = true
    }
}

#if os(macOS)
    /// Home, Activities and the server's local timeline, each in a column of
    /// its own that scrolls by itself — for a window wide enough that one
    /// timeline in the middle of it is mostly margin. An option
    /// (`MacOptions.deckKey`), off unless switched on.
    struct DeckView: View {
        let session: AccountSession
        let onAction: (StatusRowAction) -> Void

        var body: some View {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    column(Text("My Feed", bundle: .module, comment: "Timeline source")) {
                        TimelineView(
                            key: TimelineKey(mode: .home, source: .home), session: session,
                            onAction: onAction)
                    }
                    // The first column takes the keyboard when the window
                    // appears; the others when they are clicked or tabbed to.
                    column(Text("Activities", bundle: .module, comment: "Screen title")) {
                        NotificationsView(session: session, onAction: onAction)
                            .environment(\.statusListTakesFocus, false)
                    }
                    column(Text("Local", bundle: .module, comment: "Timeline source")) {
                        TimelineView(
                            key: TimelineKey(mode: .home, source: .local), session: session,
                            onAction: onAction
                        )
                        .environment(\.statusListTakesFocus, false)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .environment(\.sharesToolbar, true)
        }

        private func column(_ title: Text, @ViewBuilder content: () -> some View) -> some View {
            VStack(spacing: 0) {
                title
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AlohaMetrics.space3)
                    .padding(.vertical, AlohaMetrics.space2)
                Divider()
                content()
            }
            .frame(maxHeight: .infinity)
            .containerRelativeFrame(.horizontal) { width, _ in
                max(300, width / 3)
            }
            .overlay(alignment: .trailing) { Divider() }
        }
    }
#endif
