// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaStore
import SwiftUI

/// Shorts as a full-screen pager, one short per screen, moved through with
/// up and down on the remote (docs/09 §5).
///
/// Only the short on screen has a player. The others show their still, so
/// neighbouring pages can never play over each other, and a short scrolled
/// away stops at once. Select opens the full player, with its transport and
/// the like, boost and follow buttons; Play/Pause pauses in place, or starts
/// a short where the person turned off video autoplay; a long press offers
/// like, boost and follow here.
struct TVShortsView: View {
    @Environment(TVModel.self) private var model
    @FocusState private var focusedID: String?
    @State private var scrolledID: String?
    @State private var isOnScreen = false
    /// The short whose Play/Pause was pressed: paused where shorts play on
    /// their own, playing where they do not.
    @State private var toggledID: String?

    var body: some View {
        let feed = model.shorts
        Group {
            if feed.items.isEmpty {
                if feed.failed {
                    TVRetryMessage(
                        text: String(
                            localized: "Couldn't load shorts.", comment: "tvOS shorts failure")
                    ) {
                        await feed.retry()
                    }
                } else if feed.isEmptyAndSettled {
                    ContentUnavailableView {
                        Text("No shorts yet", comment: "tvOS empty shorts")
                    } description: {
                        Text(
                            "Short vertical clips appear here.",
                            comment: "tvOS empty shorts detail")
                    }
                } else {
                    ProgressView()
                }
            } else {
                pager(feed)
            }
        }
        .task { await feed.loadIfNeeded() }
        .onAppear { isOnScreen = true }
        .onDisappear { isOnScreen = false }
    }

    private func pager(_ feed: TVFeedModel) -> some View {
        // The short on screen: the focused one, or the one the scroll view
        // rests on while focus is up in the tab bar.
        let current = focusedID ?? scrolledID ?? feed.items.first?.displayed.id
        return ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(feed.items, id: \.displayed.id) { status in
                    let id = status.displayed.id
                    TVShortPage(
                        status: status,
                        isCurrent: isOnScreen && current == id && model.presentedVideo == nil,
                        isPlaying: UIAccessibility.isVideoAutoplayEnabled != (toggledID == id)
                    ) {
                        toggledID = toggledID == id ? nil : id
                    }
                    .focused($focusedID, equals: id)
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(id)
                    .onAppear { feed.loadMoreIfNeeded(near: id) }
                }
                if feed.failed {
                    TVRetryMessage(
                        text: String(
                            localized: "Couldn't load more shorts.", comment: "tvOS paging failure")
                    ) {
                        await feed.retry()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolledID)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .onChange(of: current) { _, _ in toggledID = nil }
    }
}

/// One short, filling the screen.
struct TVShortPage: View {
    @Environment(TVModel.self) private var model
    let status: Status
    let isCurrent: Bool
    let isPlaying: Bool
    let togglePlayback: () -> Void

    var body: some View {
        let post = status.displayed
        let title = TopShelfSnapshot.title(for: post)
        let author = post.account.bestDisplayName
        Button {
            model.presentedVideo = TVModel.PresentedVideo(status: status, position: nil)
        } label: {
            ZStack(alignment: .bottomLeading) {
                Color.black
                AsyncImage(url: TVVideoRules.video(of: status)?.previewURL) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    Color.clear
                }
                if isCurrent, let url = model.playableURL(for: status) {
                    TVInlineVideo(url: url, isPlaying: isPlaying)
                }
                VStack(alignment: .leading, spacing: 6) {
                    if title != author {
                        Text(title)
                            .font(.headline)
                            .lineLimit(2)
                    }
                    Text(author)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: 700, alignment: .leading)
                .background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
                .padding(60)
            }
        }
        .buttonStyle(TVShortButtonStyle())
        .contextMenu {
            TVPostActions(status: status)
        }
        .onPlayPauseCommand(perform: togglePlayback)
        .accessibilityLabel(
            title == author
                ? Text("Short by \(author)", comment: "tvOS short accessibility label")
                : Text("\(title), by \(author)", comment: "tvOS short accessibility label")
        )
        .task(id: isCurrent) {
            guard isCurrent else { return }
            model.previewingID = nil
            await model.loadFollowState(of: post.account)
        }
    }
}

/// A full-screen page has nowhere to lift to: the card and plain styles
/// scale the focused button, which would crop a short at the screen's
/// edges. Being on screen is the focus.
struct TVShortButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}
