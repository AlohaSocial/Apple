// SPDX-License-Identifier: MIT

import SwiftUI

/// A filled button whose contrast does not depend on what is behind it.
///
/// `.borderedProminent` draws its fill as translucent material, so white text
/// on the accent measures differently over cream, over a photograph, and over
/// a scrolling timeline — Apple's accessibility audit fails it on all three.
/// This paints the accent itself and takes the theme's matching text colour.
public struct AlohaProminentButtonStyle: ButtonStyle {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The toolbar size: same guaranteed-contrast fill, drawn for a bar's
    /// height rather than a form's. `.borderedProminent` was the style every
    /// composer Post button wore, with the audit problem that comes with it.
    var compact: Bool

    public init(compact: Bool = false) {
        self.compact = compact
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
            .foregroundStyle(palette.onAccent)
            .padding(.vertical, compact ? AlohaMetrics.space2 : AlohaMetrics.space3)
            .padding(.horizontal, AlohaMetrics.space4)
            .frame(minHeight: compact ? 34 : 44)
            .background(palette.accent.opacity(isEnabled ? 1 : 0.4), in: Capsule())
            .opacity(configuration.isPressed ? AlohaMotion.pressOpacity : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? AlohaMotion.pressScale : 1)
            .animation(reduceMotion ? nil : AlohaMotion.press, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == AlohaProminentButtonStyle {
    /// The filled accent button for forms and confirmations.
    public static var alohaProminent: AlohaProminentButtonStyle { AlohaProminentButtonStyle() }

    /// The same fill at toolbar size — the composer's Post, a sheet's commit.
    public static var alohaProminentCompact: AlohaProminentButtonStyle {
        AlohaProminentButtonStyle(compact: true)
    }
}
