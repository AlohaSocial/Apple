// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// Small, muted text buttons: the screen's one prominent action is Continue.
///
/// The text stays small; the target does not. A frame put on the button
/// from outside only moved its neighbours — the tappable part was still the
/// text, about 18 points tall — so the room goes on the label, inside the
/// button, where it is part of what a tap can hit.
struct TertiaryAction: ViewModifier {
    /// In the accent colour rather than muted: the first of two choices.
    var isEmphasised = false

    func body(content: Content) -> some View {
        content.buttonStyle(TertiaryButtonStyle(isEmphasised: isEmphasised))
    }
}

private struct TertiaryButtonStyle: ButtonStyle {
    let isEmphasised: Bool

    func makeBody(configuration: Configuration) -> some View {
        TertiaryButtonLabel(configuration: configuration, isEmphasised: isEmphasised)
    }
}

private struct TertiaryButtonLabel: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let isEmphasised: Bool

    var body: some View {
        configuration.label
            .font(.footnote)
            .foregroundStyle(isEmphasised ? palette.accent : palette.secondaryLabel)
            .opacity(configuration.isPressed || !isEnabled ? 0.55 : 1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            #if os(iOS) || os(visionOS)
                .hoverEffect(.highlight)
            #endif
    }
}
