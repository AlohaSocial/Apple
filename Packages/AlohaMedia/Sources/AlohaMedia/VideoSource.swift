// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation

/// Candidate URLs in the server-preferred order (docs/06 §3).
/// Authenticated players may move a same-origin progressive file ahead of HLS
/// because AVFoundation does not carry bearer headers to every HLS segment.
///
/// The fallback is mandatory: a 404 on a master playlist means no ladder
/// exists, and the correct response is to play the plain file — not to report a
/// broken video.
public struct VideoSource: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// A local video's transcoding ladder. Adaptive bitrate; preferred
        /// for public media and retained as fallback for authenticated media.
        case hlsLadder
        /// A federated PeerTube video's playlist, rewritten so every segment is
        /// proxied back through the instance.
        case proxiedPlaylist
        /// The plain file. `/media/{uuid}` honours `Range`, so seeking works.
        case progressive
    }

    public var url: URL
    public var kind: Kind

    public init(url: URL, kind: Kind) {
        self.url = url
        self.kind = kind
    }
}

public enum VideoSourceResolver {

    /// The ordered ladder for one attachment. The caller plays the first and
    /// falls to the next on failure, at the current position.
    public static func sources(
        for attachment: MediaAttachment,
        statusID: String,
        apiBase: URL,
        isRemote: Bool
    ) -> [VideoSource] {
        var sources: [VideoSource] = []

        if let hls = attachment.hlsURL {
            sources.append(VideoSource(url: hls, kind: .hlsLadder))
        }

        // A direct URL on the chosen instance is already a proxy/cached copy
        // for a federated post. Prefer it: not every Social version exposes
        // the optional `media/playlist` route (it returns 404 on older
        // servers), while this URL is what the status payload explicitly
        // advertises as playable.
        //
        // Only a URL **on this instance** qualifies. A federated attachment
        // that still carries the origin's URL in `url` must never reach the
        // player: Nextcloud's CSP forbids it and it would disclose the viewer
        // to a server they never chose to talk to (docs/06 §3).
        if let url = attachment.url, isVideoResource(url),
            !isRemote || isLocal(url, apiBase: apiBase)
        {
            sources.append(VideoSource(url: url, kind: .progressive))
        } else if isRemote, attachment.hlsURL == nil {
            // A federated PeerTube video with no local file needs the server
            // proxy. Never point the player at `remote_url`: that would evade
            // the instance CSP and disclose the viewer to the origin host.
            let proxied = apiBase.appending(path: "media/playlist/\(statusID)")
            sources.append(VideoSource(url: proxied, kind: .proxiedPlaylist))
        }

        return sources
    }

    /// Whether this attachment came from another instance. `remote_url` being
    /// present is the server saying so.
    public static func isRemote(_ attachment: MediaAttachment) -> Bool {
        attachment.remoteURL != nil
    }

    /// Social occasionally labels an attachment as `video` while returning a
    /// JPEG poster in `url`. AVFoundation then only reports the vague
    /// "Cannot Open" error. Reject known image resources before the player is
    /// created; `preview_url` remains exclusively for the poster image.
    private static func isVideoResource(_ url: URL) -> Bool {
        let imageExtensions: Set<String> = [
            "apng", "avif", "gif", "heic", "heif", "jpeg", "jpg", "png", "webp",
        ]
        return !imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// Whether a URL is served by the instance the person signed in to.
    ///
    /// Hosts are compared case-insensitively per RFC 3986, and the port is
    /// ignored: a server that advertises `https://cloud.example/media/…`
    /// while the account is signed in as `https://cloud.example:443/…` (or
    /// the other way round) is still the same instance.
    private static func isLocal(_ url: URL, apiBase: URL) -> Bool {
        guard let urlHost = url.host()?.lowercased(), let baseHost = apiBase.host()?.lowercased()
        else { return false }
        return urlHost == baseHost
    }
}

/// Playback policy. Autoplay is always on, on every network — what adapts is
/// the bitrate and the preload depth, never the decision (docs/06 §4).
public struct PlaybackPolicy: Sendable, Hashable {
    public var autoplayEnabled: Bool
    public var isLowPowerMode: Bool
    public var isConstrainedNetwork: Bool
    public var isExpensiveNetwork: Bool

    public init(
        autoplayEnabled: Bool = true, isLowPowerMode: Bool = false,
        isConstrainedNetwork: Bool = false, isExpensiveNetwork: Bool = false
    ) {
        self.autoplayEnabled = autoplayEnabled
        self.isLowPowerMode = isLowPowerMode
        self.isConstrainedNetwork = isConstrainedNetwork
        self.isExpensiveNetwork = isExpensiveNetwork
    }

    /// The only thing that stops autoplay is the person's own switch, and a
    /// consent decision about sensitive media — never the network.
    public func shouldAutoplay(isSensitiveAndCovered: Bool) -> Bool {
        autoplayEnabled && !isSensitiveAndCovered
    }

    /// Bounded so "always on" does not become "always downloading".
    public func shortsPreloadCount() -> Int {
        if isLowPowerMode { return 1 }
        if isConstrainedNetwork { return 1 }
        return 3
    }

    /// The cap AVFoundation applies by itself whenever the path is expensive
    /// (cellular, a personal hotspot), through the item's
    /// `preferredPeakBitRateForExpensiveNetworks`: the same video plays at a
    /// smaller rung rather than not at all. Set on every item, whatever the
    /// path is now, so a walk out of Wi-Fi range mid-video is covered too.
    public static let expensiveNetworkPeakBitRate: Double = 2_000_000

    /// The cap under Low Data Mode, which AVFoundation does not apply on its
    /// own. Low enough for a 480p rung of a ladder; a progressive file has a
    /// single bitrate and is unaffected.
    public static let constrainedNetworkPeakBitRate: Double = 800_000

    /// What to put in the item's `preferredPeakBitRate`; 0 leaves the choice
    /// to the player's own adaptive logic. Only Low Data Mode sets one here:
    /// an expensive path is the job of `expensiveNetworkPeakBitRate`, which
    /// lifts again by itself when the path does.
    public var preferredPeakBitRate: Double {
        isConstrainedNetwork ? Self.constrainedNetworkPeakBitRate : 0
    }

    /// Seconds of video to buffer ahead; 0 is the player's own choice, which
    /// on a fast network can be minutes of a video nobody finishes. Low Data
    /// Mode keeps it short.
    public var preferredForwardBufferDuration: Double {
        isConstrainedNetwork ? 10 : 0
    }

    /// Whether a picture's original may be downloaded for something nobody
    /// asked for — looking for text in it, or for a second eye. It can be
    /// many times the preview on screen, so not on a data plan and not under
    /// Low Data Mode.
    public var allowsUnaskedOriginals: Bool { !isExpensiveNetwork && !isConstrainedNetwork }

    /// How many timeline rows ahead images are fetched before they scroll
    /// into view. Ten keeps the next screenful ready on Wi-Fi; a data plan or
    /// Low Power Mode gets half that, and Low Data Mode only what the next
    /// flick is likely to reveal (docs/05 §3).
    public func timelinePrefetchDistance() -> Int {
        if isConstrainedNetwork { return 3 }
        if isExpensiveNetwork || isLowPowerMode { return 5 }
        return 10
    }

    public static let maximumLivePlayers = 3
}
