// SPDX-License-Identifier: MIT

import AVFoundation
import AlohaModels
// Only to read a session's state as it changes: GroupSession publishes it
// with `@Published` and nothing else (docs/12 §1 otherwise keeps Combine out).
import Combine
import CoreTransferable
import Foundation
import GroupActivities
import OSLog
import Observation

/// One video, as everybody on the call can play it.
///
/// The people on a FaceTime call are on different servers, under different
/// accounts, so a post id means nothing to anybody but the one who shared
/// it. What travels is the media file's own public address, which plays
/// anywhere, and the post's address for whoever wants to open it.
///
/// That address is the sharer's own server's copy and nothing else. A
/// federated video's `remote_url` — and a `url` that is still the origin's —
/// would send everybody on the call to a server none of them chose, which
/// is what docs/06 §3 keeps the player itself from doing.
nonisolated struct SharedVideo: Codable, Hashable, Sendable, Identifiable {
    let mediaURL: URL
    let postURL: URL?
    let previewURL: URL?
    let author: String
    let text: String

    var id: URL { mediaURL }

    /// The first video in a post, or nil when it has none a stranger could
    /// play: a file only the account's own token opens is no use on a call,
    /// and one only the origin serves is not this server's to hand out.
    init?(_ status: Status, attachmentID: String? = nil, apiBase: URL) {
        let target = status.displayed
        let videos = target.mediaAttachments.filter(\.isVideo)
        guard
            let attachment = attachmentID.flatMap({ id in videos.first { $0.id == id } })
                ?? videos.first,
            let url = Self.shareableURL(of: attachment, apiBase: apiBase)
        else { return nil }
        self.mediaURL = url
        self.postURL = target.url ?? URL(string: target.uri)
        self.previewURL = attachment.previewURL
        self.author = target.account.bestDisplayName
        self.text = IntentText.plain(target.content)
    }

    /// A video known only as an attachment — the media viewer's, which is
    /// handed the attachments and not their post.
    init?(_ attachment: MediaAttachment, apiBase: URL) {
        guard attachment.isVideo, let url = Self.shareableURL(of: attachment, apiBase: apiBase)
        else { return nil }
        self.mediaURL = url
        self.postURL = nil
        self.previewURL = attachment.previewURL
        self.author = ""
        self.text = attachment.description ?? ""
    }

    /// The file as the sharer's server serves it, or nil. Never
    /// `remote_url`; and for a federated video, `url` only where it is on
    /// the server itself — the rule `VideoSourceResolver` plays by. With no
    /// such copy there is nothing to share, and no "Watch together".
    static func shareableURL(of attachment: MediaAttachment, apiBase: URL) -> URL? {
        guard let url = attachment.url, isPlayableAddress(url) else { return nil }
        if attachment.remoteURL != nil {
            guard let host = url.host()?.lowercased(), host == apiBase.host()?.lowercased()
            else { return nil }
        }
        return url
    }

    /// Whether a peer may make this device fetch `url`: `https`, to a named
    /// host, with no credentials in it. Everything in an activity comes from
    /// somebody else's device, and the player fetches what it is given
    /// without asking.
    static func isPlayableAddress(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty
        else { return false }
        return url.user() == nil && url.password() == nil
    }

    /// Whether every address in it is one this device may fetch. Checked on
    /// the way in rather than trusted from the sharer's checks: the activity
    /// arrives from another device, which may run anything.
    var isAcceptableFromPeer: Bool {
        guard Self.isPlayableAddress(mediaURL) else { return false }
        if let previewURL, !Self.isPlayableAddress(previewURL) { return false }
        if let postURL, !Self.isPlayableAddress(postURL) { return false }
        return true
    }
}

/// Watching a video post, or a run of shorts, together on a FaceTime call
/// (SharePlay). The playback itself is kept in step by
/// `AVPlayerPlaybackCoordinator`; which video of the run is on is kept in
/// step by a message each time somebody moves on.
nonisolated struct WatchTogetherActivity: GroupActivity, Transferable {
    static let activityIdentifier = "social.aloha.app.watch-together"

    enum Kind: String, Codable, Sendable {
        case video, shorts
    }

    let kind: Kind
    let videos: [SharedVideo]
    let startIndex: Int

    /// Whether this device should take part. Every video is fetched from
    /// one server — the sharer's, where each was checked to come from (see
    /// `SharedVideo.shareableURL`) — so a run that points anywhere else, or
    /// anywhere but `https`, is not one this app made, and is declined.
    var isAcceptableFromPeer: Bool {
        guard !videos.isEmpty, videos.allSatisfy(\.isAcceptableFromPeer) else { return false }
        return Set(videos.compactMap { $0.mediaURL.host()?.lowercased() }).count == 1
    }

    var metadata: GroupActivityMetadata {
        var metadata = GroupActivityMetadata()
        metadata.type = .watchTogether
        metadata.title =
            kind == .shorts
            ? String(
                localized: "Shorts together", bundle: .module, comment: "SharePlay activity title")
            : String(
                localized: "Watch together", bundle: .module, comment: "SharePlay activity title")
        if videos.indices.contains(startIndex) {
            let first = videos[startIndex]
            if !first.author.isEmpty { metadata.subtitle = first.author }
            metadata.fallbackURL = first.postURL
        }
        return metadata
    }

    /// Offered in the share sheet as "SharePlay" when there is no call yet,
    /// so the person can start one with the people they pick.
    static var transferRepresentation: some TransferRepresentation {
        GroupActivityTransferRepresentation { $0 }
    }
}

/// Which video of the run everybody is on, sent when somebody moves.
private nonisolated struct WatchTogetherPosition: Codable, Sendable {
    let index: Int
}

#if os(visionOS)
    /// The session, carried to `WatchTogether.seatSideBySide` and back.
    /// `GroupSession` is not marked `Sendable`, but GroupActivities makes its
    /// `systemCoordinator` getter nonisolated and async — an API meant to be
    /// called away from the main actor — and the session is only read there,
    /// never changed.
    private nonisolated struct SeatedSession: @unchecked Sendable {
        let session: GroupSession<WatchTogetherActivity>
    }
#endif

/// The one SharePlay session the app takes part in, and the switch that
/// says whether it can take part at all.
///
/// SharePlay needs the Group Activities entitlement, which needs the
/// capability on the App ID: only a team that has enabled it can sign a
/// build that carries it. `ALOHA_SHAREPLAY` (`Supporting/Aloha.xcconfig`)
/// picks the entitlements and writes `AlohaSharePlayEnabled` into the
/// Info.plist, so a build without the entitlement never shows a "Watch
/// together" button that would do nothing.
@MainActor
@Observable
final class WatchTogether {
    static let shared = WatchTogether()

    private let logger = Logger(subsystem: "social.aloha.app", category: "shareplay")

    /// Whether this build is entitled to SharePlay.
    static var isEnabled: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "AlohaSharePlayEnabled") as? String) == "YES"
    }

    /// The session being watched, while there is one.
    private(set) var session: GroupSession<WatchTogetherActivity>?
    private(set) var videos: [SharedVideo] = []
    private(set) var kind: WatchTogetherActivity.Kind = .video
    /// Which of `videos` is on, the same for everybody.
    private(set) var index = 0
    /// What the shell presents the shared player from.
    var isPresenting = false

    @ObservationIgnored private var messenger: GroupSessionMessenger?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var isListening = false

    private init() {}

    var current: SharedVideo? { videos[safe: index] }

    /// Waits for sessions for as long as the app runs: one this device
    /// starts, and one somebody else on the call starts and this person
    /// joins from the system's banner.
    func listen() async {
        guard Self.isEnabled, !isListening else { return }
        isListening = true
        defer { isListening = false }
        for await session in WatchTogetherActivity.sessions() {
            join(session)
        }
    }

    /// "Watch together". On a call, the system starts it at once — or asks
    /// whether to share it or watch alone, as it does for every app. With
    /// no call, `prepareForActivation` says so and the caller offers the
    /// share sheet instead (`WatchTogetherButton`).
    func start(_ activity: WatchTogetherActivity) async {
        switch await activity.prepareForActivation() {
        case .activationPreferred:
            do {
                _ = try await activity.activate()
            } catch {
                logger.error(
                    "SharePlay did not start: \(error.localizedDescription, privacy: .public)")
            }
        case .activationDisabled, .cancelled:
            break
        @unknown default:
            break
        }
    }

    /// Moves everybody to another video of the run.
    func move(to newIndex: Int) {
        guard videos.indices.contains(newIndex), newIndex != index else { return }
        index = newIndex
        guard let messenger else { return }
        Task {
            try? await messenger.send(WatchTogetherPosition(index: newIndex))
        }
    }

    /// Leaves the session; the others carry on without this person.
    func leave() {
        session?.leave()
        reset()
    }

    private func join(_ newSession: GroupSession<WatchTogetherActivity>) {
        guard newSession.activity.isAcceptableFromPeer else {
            logger.notice("declined a SharePlay session whose videos are not on one https server")
            newSession.leave()
            return
        }
        session?.leave()
        reset()
        session = newSession
        videos = newSession.activity.videos
        kind = newSession.activity.kind
        index = min(max(newSession.activity.startIndex, 0), max(videos.count - 1, 0))
        let messenger = GroupSessionMessenger(session: newSession)
        self.messenger = messenger
        #if os(visionOS)
            // Seated first: the system places everybody's Persona from the
            // configuration it finds when this device joins.
            Task { [weak self] in
                await Self.seatSideBySide(SeatedSession(session: newSession))
                guard self?.session === newSession else { return }
                newSession.join()
            }
        #else
            newSession.join()
        #endif
        isPresenting = true

        tasks.append(
            Task { [weak self] in
                for await (message, _) in messenger.messages(of: WatchTogetherPosition.self) {
                    guard let self, self.videos.indices.contains(message.index) else { continue }
                    self.index = message.index
                }
            })
        tasks.append(
            Task { [weak self] in
                for await state in newSession.$state.values {
                    if case .invalidated = state {
                        self?.reset()
                        return
                    }
                }
            })
    }

    #if os(visionOS)
        /// Everybody side by side, facing the video, as in a cinema — the
        /// spatial Personas of the people on the call sit beside this person
        /// rather than wherever the system would put them. Watching is what
        /// the activity is for, so there is no conversational circle, and no
        /// immersive space: the player is a window.
        nonisolated private static func seatSideBySide(_ seated: SeatedSession) async {
            guard let coordinator = await seated.session.systemCoordinator else { return }
            var configuration = SystemCoordinator.Configuration()
            configuration.spatialTemplatePreference = .sideBySide
            configuration.supportsGroupImmersiveSpace = false
            coordinator.configuration = configuration
        }
    #endif

    private func reset() {
        for task in tasks { task.cancel() }
        tasks = []
        messenger = nil
        session = nil
        videos = []
        index = 0
        isPresenting = false
    }
}
