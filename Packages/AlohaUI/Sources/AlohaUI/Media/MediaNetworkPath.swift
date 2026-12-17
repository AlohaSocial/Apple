// SPDX-License-Identifier: MIT

import AVFoundation
import AlohaMedia
import Foundation
import Network
import Observation

/// What the network path says about the cost of media: Low Data Mode and
/// expensive paths, as the players and the image prefetch need them
/// (docs/06 §4).
///
/// One monitor for the process, started the first time anything asks. The
/// sync engine's `NetworkConditions` answers a different question — whether
/// to poll at all — and belongs to the app environment, which a player deep
/// in a view tree has no way to reach.
@MainActor
@Observable
final class MediaNetworkPath {
    static let shared = MediaNetworkPath()

    /// Low Data Mode, on the Wi-Fi network or for cellular as a whole.
    private(set) var isConstrained = false
    /// Cellular, or a network the system marks expensive — a personal
    /// hotspot is Wi-Fi to the device and a data plan to the person.
    private(set) var isExpensive = false

    @ObservationIgnored private var monitor: NWPathMonitor?

    private init() {
        start()
    }

    /// The policy for media opened now: the path as last reported, Low
    /// Power Mode as it is at this moment, and the person's autoplay switch.
    func policy(autoplay: Bool = true) -> PlaybackPolicy {
        PlaybackPolicy(
            autoplayEnabled: autoplay,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            isConstrainedNetwork: isConstrained,
            isExpensiveNetwork: isExpensive)
    }

    private func start() {
        let monitor = NWPathMonitor()
        // `@Sendable` by hand, for the reason `NextVideoPreloader` gives: the
        // monitor calls this on its own queue, and a handler inferred
        // main-actor-isolated traps there (IsolationTests).
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            let constrained = path.isConstrained
            let expensive = path.isExpensive || path.usesInterfaceType(.cellular)
            Task { @MainActor [weak self] in
                self?.apply(isConstrained: constrained, isExpensive: expensive)
            }
        }
        monitor.start(queue: DispatchQueue(label: "social.aloha.app.media-path"))
        self.monitor = monitor
    }

    /// Written only on a change, so an update that says what was already
    /// known does not invalidate every view reading it.
    private func apply(isConstrained: Bool, isExpensive: Bool) {
        if self.isConstrained != isConstrained { self.isConstrained = isConstrained }
        if self.isExpensive != isExpensive { self.isExpensive = isExpensive }
    }
}

extension AVPlayerItem {
    /// The bitrate and buffer a policy asks for. The expensive-network cap is
    /// set on every item, because AVFoundation applies it only while the path
    /// is expensive and lifts it by itself when it no longer is; Low Data Mode
    /// has no such switch in AVFoundation, so its cap is applied here.
    func adopt(_ policy: PlaybackPolicy) {
        preferredPeakBitRateForExpensiveNetworks = PlaybackPolicy.expensiveNetworkPeakBitRate
        preferredPeakBitRate = policy.preferredPeakBitRate
        preferredForwardBufferDuration = policy.preferredForwardBufferDuration
    }
}
