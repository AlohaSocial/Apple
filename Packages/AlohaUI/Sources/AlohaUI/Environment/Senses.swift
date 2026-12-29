// SPDX-License-Identifier: MIT

import Foundation
import Observation
import SwiftUI

#if os(iOS) || os(visionOS)
    import UIKit
#endif
#if os(watchOS)
    import WatchKit
#endif
#if os(macOS)
    import AppKit
#elseif canImport(AudioToolbox) && !os(watchOS)
    import AudioToolbox
#endif

/// Sound and touch, per device.
///
/// Nextcloud Social's `services/senses.js` and `SensesSettings.vue`: a tick on
/// a like, a chime for a direct message, a tap in the hand. Nothing goes to the
/// server — both switches are about the device in front of the reader — so they
/// live in `UserDefaults` beside the theme rather than in the account.
///
/// **Sound is off until it is turned on**, which is the web's rule and the
/// right one for an app somebody opens on a train. Touch answers to its own
/// switch only. It used to go quiet under Reduce Motion as well, but the
/// system does not tie the two together — Reduce Motion is about what moves
/// on screen — so a person who wanted the taps had no way to keep them.
@MainActor
@Observable
public final class Senses {
    public var soundsEnabled: Bool {
        didSet { UserDefaults.standard.set(soundsEnabled, forKey: Self.soundKey) }
    }

    public var hapticsEnabled: Bool {
        didSet { UserDefaults.standard.set(hapticsEnabled, forKey: Self.hapticKey) }
    }

    /// One per app. A cue belongs to the device, not to an account or a
    /// window, and the places worth one — a like button, the composer, an
    /// arriving message — are scattered enough that threading an instance
    /// through them all would be its own kind of noise.
    public static let shared = Senses()

    nonisolated private static let soundKey = "aloha.senses.sound"
    nonisolated private static let hapticKey = "aloha.senses.haptics"

    public init() {
        // Sound off by default; touch on, because a phone taps for everything
        // else already and its absence reads as a broken button.
        soundsEnabled = UserDefaults.standard.bool(forKey: Self.soundKey)
        hapticsEnabled =
            UserDefaults.standard.object(forKey: Self.hapticKey) as? Bool ?? true
    }

    /// The moments worth a sound or a tap. Nothing else gets one: a cue for
    /// every scroll is a cue for nothing.
    public enum Cue: Sendable, Hashable, CaseIterable {
        /// A soft tick.
        case like
        /// Taking a like back: a release rather than a tap, clearly softer
        /// than the like it undoes.
        case unlike
        /// A breath of air as a post goes out.
        case post
        /// Two notes, for a direct message arriving.
        case directMessage
        /// A boost or a reaction — the same tick as a like, one step heavier.
        case interact
        /// A choice landing: a poll vote, a filter chip. Lighter than a like —
        /// a selection is frequent and should feel like a detent, not a event.
        case select
        /// Something kept for later: a bookmark clicking into place.
        case save
        /// Something did not work.
        case failure

        /// iOS's system sound for the cue. These IDs mean nothing on the
        /// Mac, where `AudioServicesPlaySystemSound` with them is silent.
        var systemSoundID: UInt32 {
            switch self {
            case .like, .interact: 1103  // Tink
            case .unlike, .select: 1103  // Tink — a selection is the same tick, quieter in the hand
            case .save: 1104
            case .post: 1004  // SentMessage
            case .directMessage: 1003  // ReceivedMessage
            case .failure: 1053
            }
        }

        /// The Mac's named system sound for the cue — the ones in System
        /// Settings → Sound, which every Mac has.
        var macSoundName: String {
            switch self {
            case .like, .interact, .select, .unlike: "Tink"
            case .save: "Pop"
            case .post: "Blow"
            case .directMessage: "Glass"
            case .failure: "Basso"
            }
        }
    }

    /// The sound switch as stored, for code that cannot wait for the main
    /// actor: the notification centre asks off it whether a foreground alert
    /// should make its own sound.
    nonisolated static var storedSoundsEnabled: Bool {
        UserDefaults.standard.bool(forKey: soundKey)
    }

    /// Plays whichever of the two the reader has asked for. Safe to call from
    /// anywhere; does nothing at all when both are off.
    public func feel(_ cue: Cue) {
        if soundsEnabled { play(cue) }
        if hapticsEnabled { buzz(cue) }
    }

    /// The sound on its own, for the Listen button in Settings — somebody
    /// should be able to hear what they are turning on before they turn it on.
    public func play(_ cue: Cue) {
        #if os(macOS)
            // A named sound is one shared instance: a second like while the
            // first tick still rings would otherwise be swallowed.
            guard let sound = NSSound(named: NSSound.Name(cue.macSoundName)) else { return }
            sound.stop()
            sound.play()
        #elseif canImport(AudioToolbox) && !os(watchOS)
            AudioServicesPlaySystemSound(SystemSoundID(cue.systemSoundID))
        #endif
    }

    /// Whether a haptic may play: the app's own switch, nothing else. The one
    /// rule both haptic paths — `feel` and `alohaSensoryFeedback` — answer to.
    nonisolated static func allowsHaptics(enabled: Bool) -> Bool {
        enabled
    }

    private func buzz(_ cue: Cue) {
        guard Self.allowsHaptics(enabled: hapticsEnabled) else { return }
        #if os(iOS)
            switch cue {
            case .failure:
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            case .select:
                UISelectionFeedbackGenerator().selectionChanged()
            case .unlike:
                // A soft release: present, but deliberately quieter than the
                // like it takes back.
                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
            case .post:
                // A post going out is the one thing worth a clear success.
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .save:
                // The crisp click of a detent: a bookmark settling into place.
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.8)
            case .like, .interact, .directMessage:
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        #elseif os(watchOS)
            switch cue {
            case .failure: WKInterfaceDevice.current().play(.failure)
            case .post, .save: WKInterfaceDevice.current().play(.success)
            case .directMessage: WKInterfaceDevice.current().play(.notification)
            default: WKInterfaceDevice.current().play(.click)
            }
        #elseif os(macOS)
            // A Force Touch trackpad taps back while a finger rests on it, the
            // way it does when a window snaps into place; elsewhere this does
            // nothing at all.
            let pattern: NSHapticFeedbackManager.FeedbackPattern =
                switch cue {
                case .like, .interact, .select, .unlike: .alignment
                case .post, .directMessage, .save, .failure: .levelChange
                }
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        #endif
    }
}

/// `sensoryFeedback` that answers to the app's Haptics switch, as
/// `Senses.feel` does. The plain modifier did not, so switching haptics off in
/// Settings left nine places still tapping.
private struct GatedSensoryFeedback<Trigger: Equatable>: ViewModifier {
    let feedback: SensoryFeedback
    let trigger: Trigger
    let condition: (Trigger, Trigger) -> Bool

    func body(content: Content) -> some View {
        let allowed = Senses.allowsHaptics(enabled: Senses.shared.hapticsEnabled)
        let condition = condition
        content.sensoryFeedback(feedback, trigger: trigger) { old, new in
            allowed && condition(old, new)
        }
    }
}

extension View {
    /// A haptic when `trigger` changes and `condition` agrees — and the
    /// person has not turned haptics off.
    ///
    /// Trigger on what the person did, not on state a refresh can also set:
    /// a favourite the server confirms on the next page load is not a tap.
    func alohaSensoryFeedback<Trigger: Equatable>(
        _ feedback: SensoryFeedback, trigger: Trigger,
        condition: @escaping (Trigger, Trigger) -> Bool = { _, _ in true }
    ) -> some View {
        modifier(GatedSensoryFeedback(feedback: feedback, trigger: trigger, condition: condition))
    }
}
