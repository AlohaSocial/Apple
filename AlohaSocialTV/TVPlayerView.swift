// SPDX-License-Identifier: MIT

import AVKit
import AlohaMedia
import AlohaModels
import AlohaStore
import SwiftUI

extension TVModel {
    /// What the player opens for a post: the first rung of the phone's
    /// three-step ladder, by the same rule — never a federated video's origin
    /// host.
    func playableURL(for status: Status) -> URL? {
        guard let video = TVVideoRules.video(of: status) ?? status.displayed.mediaAttachments.first,
            let apiBase
        else { return nil }
        return VideoSourceResolver.sources(
            for: video, statusID: status.displayed.id, apiBase: apiBase,
            isRemote: VideoSourceResolver.isRemote(video)
        ).first?.url
    }
}

/// The full-screen player: the standard tvOS transport, with subtitle and
/// audio selection, and like, boost and follow in its transport bar
/// (docs/09 §5).
struct TVPlayerView: View {
    @Environment(TVModel.self) private var model
    let status: Status
    /// Seconds in, for a video picked up where it was left.
    var startAt: Double?

    @State private var player: AVPlayer?
    @State private var ticker: Any?

    var body: some View {
        TVPlayerController(player: player, actions: actions)
            .ignoresSafeArea()
            .task {
                await prepare()
                await model.loadFollowState(of: status.displayed.account)
            }
            .onDisappear { finish() }
    }

    /// The transport bar's own buttons, drawn from the model so a press shows
    /// at once.
    private var actions: [UIMenuElement] {
        let model = model
        let status = status
        let account = status.displayed.account
        var items: [UIMenuElement] = []

        let liked = model.isFavourited(status)
        items.append(
            UIAction(
                title: liked
                    ? String(localized: "Remove from favorites", comment: "tvOS post action")
                    : String(localized: "Favorite", comment: "tvOS post action"),
                image: UIImage(systemName: liked ? "heart.fill" : "heart"),
                state: liked ? .on : .off
            ) { _ in
                Task { await model.toggleFavourite(status) }
            })

        if model.canBoost(status) {
            let boosted = model.isBoosted(status)
            items.append(
                UIAction(
                    title: boosted
                        ? String(localized: "Undo boost", comment: "tvOS post action")
                        : String(localized: "Boost", comment: "tvOS post action"),
                    image: UIImage(systemName: "arrow.2.squarepath"),
                    state: boosted ? .on : .off
                ) { _ in
                    Task { await model.toggleBoost(status) }
                })
        }

        if !model.isOwn(account) {
            let state = model.followState(of: account)
            let name = account.bestDisplayName
            let title: String
            let symbol: String
            switch state {
            case .following:
                title = String(localized: "Unfollow \(name)", comment: "tvOS follow action")
                symbol = "person.badge.minus"
            case .requested:
                title = String(localized: "Withdraw follow request", comment: "tvOS follow action")
                symbol = "person.badge.clock"
            case .notFollowing, .unknown:
                title = String(localized: "Follow \(name)", comment: "tvOS follow action")
                symbol = "person.badge.plus"
            }
            items.append(
                UIAction(title: title, image: UIImage(systemName: symbol)) { _ in
                    Task { await model.toggleFollow(account) }
                })
        }
        return items
    }

    /// Leaving the player says where it stopped, then redraws the Continue
    /// Watching shelf and the Top Shelf, so the video just watched is offered
    /// back from there (docs/09 §5).
    private func finish() {
        guard let player else { return }
        player.pause()
        if let ticker { player.removeTimeObserver(ticker) }
        ticker = nil
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? .nan
        let statusID = status.displayed.id
        Task {
            await model.reportWatched(
                statusID: statusID, position: position, duration: duration, isFinal: true)
            await model.loadContinueWatching()
        }
    }

    /// Reports as the video goes, as the phone does, so a TV switched off
    /// mid-film still left a position behind.
    private func startReporting(_ player: AVPlayer) {
        let statusID = status.displayed.id
        let model = model
        ticker = player.addPeriodicTimeObserver(
            forInterval: CMTime(
                seconds: WatchPositionRules.reportInterval, preferredTimescale: 600),
            queue: .main
        ) { [weak player] time in
            let duration = player?.currentItem?.duration.seconds ?? .nan
            _ = MainActor.assumeIsolated {
                Task {
                    await model.reportWatched(
                        statusID: statusID, position: time.seconds, duration: duration)
                }
            }
        }
    }

    private func prepare() async {
        guard player == nil, let url = model.playableURL(for: status) else { return }
        // Whatever card was previewing stops: one video plays at a time.
        model.previewingID = nil

        let created = AVPlayer(url: url)
        player = created
        if let startAt, startAt > 0 {
            await created.seek(to: CMTime(seconds: startAt, preferredTimescale: 600))
        }
        startReporting(created)
        created.play()
    }
}

/// `AVPlayerViewController` itself, because SwiftUI's `VideoPlayer` has no
/// way to put buttons in the transport bar.
struct TVPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer?
    let actions: [UIMenuElement]

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.transportBarCustomMenuItems = actions
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
        controller.transportBarCustomMenuItems = actions
    }
}

/// A video with no controls, looping: a card's muted preview, and the short
/// on screen. Its player lives exactly as long as the view, so a card that
/// loses focus or a short scrolled away stops at once.
struct TVInlineVideo: UIViewRepresentable {
    let url: URL
    var isMuted = false
    var isPlaying = true
    /// A card is filled edge to edge; a short is shown whole.
    var fills = false

    func makeUIView(context: Context) -> TVInlineVideoView {
        let view = TVInlineVideoView()
        view.start(url: url, isMuted: isMuted, fills: fills)
        view.setPlaying(isPlaying)
        return view
    }

    func updateUIView(_ view: TVInlineVideoView, context: Context) {
        view.setMuted(isMuted)
        view.setPlaying(isPlaying)
    }

    static func dismantleUIView(_ view: TVInlineVideoView, coordinator: ()) {
        view.stop()
    }
}

final class TVInlineVideoView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?

    /// Always one: `layerClass` says so.
    private var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }

    func start(url: URL, isMuted: Bool, fills: Bool) {
        let player = AVQueuePlayer()
        player.isMuted = isMuted
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        playerLayer?.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        playerLayer?.player = player
        self.player = player
    }

    func setMuted(_ muted: Bool) {
        player?.isMuted = muted
    }

    func setPlaying(_ playing: Bool) {
        if playing { player?.play() } else { player?.pause() }
    }

    func stop() {
        player?.pause()
        looper?.disableLooping()
        looper = nil
        playerLayer?.player = nil
        player = nil
    }
}
