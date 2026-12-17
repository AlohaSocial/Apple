// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// What a screen shows when it has nothing to show.
///
/// Quiet on purpose: a muted glyph, a short title, a footnote and — where
/// there is something useful to do — a small bordered button. The tinted
/// 96-point circle, the prominent button and the spring it grew in with were
/// louder than the content they stood in for, and an empty list is not news.
/// The same family as the failed-load placeholder (`AlohaErrorStrip`'s
/// `.placeholder` style), so an empty screen and a failed one read alike.
public struct EmptyStateView<Action: View>: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let symbol: String
    private let title: Text
    private let message: Text?
    private let action: Action

    @State private var hasAppeared = false

    public init(
        symbol: String, title: Text, message: Text? = nil,
        @ViewBuilder action: () -> Action = { EmptyView() }
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.action = action()
    }

    public var body: some View {
        VStack(spacing: AlohaMetrics.space3) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(palette.tertiaryLabel)
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)

            VStack(spacing: AlohaMetrics.space1) {
                title
                    .font(.headline)
                    .foregroundStyle(palette.label)
                if let message {
                    message
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryLabel)
                }
            }
            .multilineTextAlignment(.center)

            action
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AlohaMetrics.space6)
        .padding(.horizontal, AlohaMetrics.space4)
        // A soft fade in rather than a spring, and nothing at all under
        // Reduce Motion.
        .opacity(hasAppeared || reduceMotion ? 1 : 0)
        .onAppear {
            if reduceMotion {
                hasAppeared = true
            } else {
                withAnimation(.easeOut(duration: 0.2)) { hasAppeared = true }
            }
        }
    }
}
