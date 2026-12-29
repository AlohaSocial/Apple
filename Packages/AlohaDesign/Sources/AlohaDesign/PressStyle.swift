// SPDX-License-Identifier: MIT

import SwiftUI

/// The press every plain button in the app shares: the label draws in and
/// dims the moment the finger lands, and springs back on release.
///
/// `.plain` gave a tap no answer at all — the glyph only changed once the
/// action's state did, which for a like is after the optimistic write. This
/// is the missing beat between "finger down" and "state changed": physical,
/// instant, and gone entirely under Reduce Motion.
///
/// For buttons that already carry their own press look — `.alohaProminent`,
/// the system's bordered styles — this would double the effect; it is for
/// the borderless controls that make up most of the timeline.
public struct AlohaPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far the label draws in. `AlohaMotion.pressScale` for everything
    /// that is not itself tiny.
    var scale: Double = AlohaMotion.pressScale
    /// Tighter for small fixed-size glyphs, where the default would read as
    /// a lurch rather than a press.
    public init(scale: Double = AlohaMotion.pressScale) {
        self.scale = scale
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? scale : 1)
            .opacity(configuration.isPressed ? AlohaMotion.pressOpacity : 1)
            .animation(AlohaMotion.press, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == AlohaPressStyle {
    /// The shared press feedback for borderless buttons.
    public static var alohaPress: AlohaPressStyle { AlohaPressStyle() }

    /// The same, drawn in tighter for small glyph controls.
    public static var alohaPressTight: AlohaPressStyle { AlohaPressStyle(scale: 0.9) }
}
