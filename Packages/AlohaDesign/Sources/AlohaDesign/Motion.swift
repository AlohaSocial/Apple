// SPDX-License-Identifier: MIT

import SwiftUI

/// The app's motion language: one place where a duration, a curve or a spring
/// is decided, so a like lands the same way in the timeline, in Shorts and on
/// the Mac.
///
/// The rule the numbers follow: ordinary interactions are quick and nearly
/// critically damped — they answer the finger, they do not perform for it.
/// Springs with real overshoot are reserved for the moments that are meant to
/// be felt, like a heart landing. Nothing here waits: the longest duration is
/// shorter than a blink, because an animation that makes somebody wait is a
/// delay, not a delight.
///
/// Callers still answer Reduce Motion themselves (`reduceMotion ? nil : …`);
/// these tokens only say *how* something moves, never *whether* it may.
public nonisolated enum AlohaMotion: Sendable {
    // MARK: - Durations (seconds)

    /// A press answering the finger. Nothing should take longer.
    public static let instant: Double = 0.12
    /// Small state changes: a spoiler opening, a caption expanding.
    public static let quick: Double = 0.18
    /// Ordinary transitions: fades, chrome appearing, selection moving.
    public static let standard: Double = 0.25
    /// A large surface moving: a page turning, a tint washing over a photo.
    public static let slow: Double = 0.4
    /// The one celebration: a burst of hearts lives exactly this long, in
    /// step with the haptic tick it lands with.
    public static let celebration: Double = 0.5

    // MARK: - Press feedback

    /// How far a pressed control draws in. Small on purpose: the finger
    /// already knows it pressed, the shrink only confirms it landed.
    public static let pressScale: Double = 0.96
    /// How far a pressed control fades. Enough to read as "down", not enough
    /// to look disabled.
    public static let pressOpacity: Double = 0.6

    // MARK: - Springs

    /// A control answering a press: fast, no overshoot.
    public static let press = Animation.spring(response: 0.22, dampingFraction: 0.9)
    /// Selection and small toggles: quick with a hint of life.
    public static let snap = Animation.spring(response: 0.3, dampingFraction: 0.8)
    /// A heart landing — in a row, in Shorts, in the viewer. The one spring
    /// allowed a real bounce.
    public static let heart = Animation.spring(response: 0.32, dampingFraction: 0.55)
    /// A state settling after its overshoot: boosts, follows, mode changes.
    public static let settle = Animation.spring(response: 0.42, dampingFraction: 0.7)
    /// A card or tile rising to meet a pointer.
    public static let lift = Animation.spring(response: 0.28, dampingFraction: 0.8)
    /// A whole surface travelling: media opening, a page sliding.
    public static let page = Animation.spring(response: 0.38, dampingFraction: 0.82)
    /// Pinch, double-tap and drag-release in the media viewer: one zoom feel
    /// whether the gesture was a pinch or a flick.
    public static let zoom = Animation.spring(response: 0.35, dampingFraction: 0.8)

    // MARK: - Easings

    /// Content appearing or leaving: quick out, no fade-in delay.
    public static let fadeOut = Animation.easeOut(duration: quick)
    /// The same over the standard beat — scrolls, notices, anything that was
    /// tuned to a quarter-second fade.
    public static let fadeStandard = Animation.easeOut(duration: standard)
    /// The standard dissolve.
    public static let crossfade = Animation.easeInOut(duration: standard)
    /// A page or panel travelling: the system's smooth curve.
    public static let pageTurn = Animation.smooth(duration: standard)

    /// A fade over an arbitrary length — for the cases a fixed token cannot
    /// name, like the celebration's own clock.
    public static func fade(_ duration: Double) -> Animation {
        .easeOut(duration: duration)
    }
}
