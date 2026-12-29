// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// The shape of a post, shimmering, while the first page is on its way.
///
/// A cold launch used to show an empty screen, which reads as "broken" rather
/// than "working". Three of these read as the app doing something.
struct SkeletonRow: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.alohaMetrics) private var metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let hasMedia: Bool

    @State private var phase: Double = -1

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.density.rowSpacing) {
            HStack(alignment: .top, spacing: AlohaMetrics.space3) {
                Circle()
                    .fill(fill)
                    .frame(width: metrics.avatarSize, height: metrics.avatarSize)

                VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                    bar(width: 116, height: 13)
                    bar(width: 150, height: 10)
                }
                .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: AlohaMetrics.space2 + 2) {
                bar(width: nil, height: 15)
                bar(width: 230, height: 15)
                if hasMedia {
                    RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                        .fill(fill)
                        .aspectRatio(4.0 / 5.0, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, AlohaMetrics.space1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, metrics.density.rowPadding)
        .task(id: reduceMotion) {
            phase = -1
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) {
                phase = 2
            }
        }
        .accessibilityHidden(true)
    }

    private func bar(width: CGFloat?, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(fill)
            .frame(maxWidth: width ?? .infinity)
            .frame(height: height)
    }

    /// The sweep is a gradient moved across the shape rather than an opacity
    /// pulse: it reads as light travelling, not as flicker.
    private var fill: some ShapeStyle {
        let position = reduceMotion ? -1 : phase
        return LinearGradient(
            stops: [
                .init(color: palette.surfaceRaised, location: 0),
                .init(color: palette.separator.opacity(0.55), location: 0.5),
                .init(color: palette.surfaceRaised, location: 1),
            ],
            startPoint: UnitPoint(x: position, y: 0.5),
            endPoint: UnitPoint(x: position + 1, y: 0.5))
    }
}
