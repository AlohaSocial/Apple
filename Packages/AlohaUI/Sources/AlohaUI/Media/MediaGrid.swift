// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaMedia
import AlohaModels
import SwiftUI

/// A status's attachments, laid out by count, obeying the reading policy for
/// sensitive media.
public struct MediaGrid: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.mediaTransition) private var mediaTransition

    private let attachments: [MediaAttachment]
    private let isSensitive: Bool
    private let policy: SensitiveMediaPolicy
    private let rowHeightLimit: Double
    private let onOpen: (Int) -> Void

    @State private var isRevealed = false

    public init(
        attachments: [MediaAttachment], isSensitive: Bool,
        policy: SensitiveMediaPolicy, rowHeightLimit: Double? = nil,
        onOpen: @escaping (Int) -> Void
    ) {
        self.attachments = attachments
        self.isSensitive = isSensitive
        self.policy = policy
        self.rowHeightLimit = rowHeightLimit ?? Self.maximumRowHeight
        self.onOpen = onOpen
    }

    public var body: some View {
        // `hide_all` is PeerTube's *hide*: not drawn, and no button to draw it —
        // opening the post is what it takes (docs/02 §2).
        if shouldCover && policy == .hideAll {
            hiddenNotice
        } else {
            ZStack {
                grid
                if shouldCover && !isRevealed { cover }
            }
            .clipShape(
                RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
            )
            // A shadow rather than an outline: one line fewer, and a pale
            // photograph still lifts off the page. Tight to the picture — a
            // softer, further-reaching one washed over the row beneath it.
            .shadow(color: shadowTint, radius: 5, y: 2)
        }
    }

    /// The photograph's own average colour, so the shadow under it belongs to
    /// the picture rather than being a generic grey.
    private var shadowTint: Color {
        guard let hash = attachments.first?.blurhash,
            let average = BlurHash.averageColour(hash)
        else { return .black.opacity(0.10) }
        return Color(red: average.red, green: average.green, blue: average.blue).opacity(0.18)
    }

    /// Nothing in a row is drawn taller than 4:5, and never taller than this.
    nonisolated static let minimumRowAspect: Double = 0.8
    /// `nonisolated`: the timeline's prefetch, off the main actor, sizes its
    /// requests by it.
    nonisolated static let maximumRowHeight: Double = 300
    /// Keep a post's author and actions in reach around a portrait preview.
    nonisolated static func previewHeight(viewport: CGFloat, usesSidebar: Bool) -> Double {
        guard usesSidebar, viewport > 0 else { return timelineRowHeightLimit }
        return min(timelineRowHeightLimit, max(maximumRowHeight, viewport * 0.6))
    }

    nonisolated static let timelineRowHeightLimit: Double = 700

    private var shouldCover: Bool {
        isSensitive && !policy.allowsAutomaticReveal
    }

    @ViewBuilder
    private var grid: some View {
        switch attachments.count {
        case 0:
            EmptyView()
        case 1:
            // A portrait video at its true aspect swallows the screen. The
            // row shows it at a bounded height; the viewer shows it whole.
            cell(attachments[0], index: 0)
                .aspectRatio(
                    max(attachments[0].displayAspectRatio, Self.minimumRowAspect),
                    contentMode: .fit
                )
                .frame(maxHeight: rowHeightLimit)
        case 2:
            HStack(spacing: 2) {
                cell(attachments[0], index: 0)
                cell(attachments[1], index: 1)
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
        default:
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 2), GridItem(.flexible(), spacing: 2)],
                spacing: 2
            ) {
                ForEach(Array(attachments.prefix(4).enumerated()), id: \.element.id) {
                    index, attachment in
                    cell(attachment, index: index)
                        .aspectRatio(1, contentMode: .fill)
                }
            }
        }
    }

    private func cell(_ attachment: MediaAttachment, index: Int) -> some View {
        Button {
            onOpen(index)
        } label: {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(
                    url: attachment.displayImageURL,
                    blurhash: attachment.blurhash,
                    accessibilityText: attachment.description
                )

                if attachment.type.isPlayable {
                    Image(systemName: AlohaSymbol.play)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 56, height: 56)
                        .alohaGlassEffect(.regular.interactive(), in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }

                if let duration = attachment.duration, duration > 0 {
                    Text(verbatim: Self.durationText(duration))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(8)
                        .frame(
                            maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing
                        )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                // An ALT badge appears only where a description genuinely
                // exists — never a fake one (docs/06 §8).
                if attachment.hasAltText {
                    Text("ALT", bundle: .module, comment: "Badge on media that carries alt text")
                        .font(AlohaType.micro.weight(.bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(8)
                }
            }
        }
        .buttonStyle(.plain)
        .mediaTransitionSource(id: attachment.id, in: mediaTransition)
        // A still picture drags out as itself; video and covered media do
        // not, the second because hiding it is the point of the cover.
        .modifier(
            ImageDragSource(
                url: attachment.type == .image && !(shouldCover && !isRevealed)
                    ? attachment.url : nil)
        )
        .accessibilityLabel(
            attachment.description.map { Text($0) }
                ?? Text(
                    "Media without a description", bundle: .module, comment: "Accessibility label")
        )
        .accessibilityAddTraits(.isButton)
    }

    /// `m:ss` for a clip's length on its thumbnail. Never localised: a
    /// colon-and-two-digits clock is the same everywhere.
    ///
    /// The bound matters: a server may send any number as a duration
    /// (`1e20` is valid JSON and was in a fixture), and `Int(_:)` traps on
    /// anything outside `Int`'s range — a crash from one bad attachment.
    /// Nothing plays for longer than a day here, so the clock saturates.
    nonisolated static func durationText(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let clamped = min(max(seconds, 0), 86_400)
        let total = Int(clamped.rounded())
        return "\(total / 60):\(total % 60 < 10 ? "0" : "")\(total % 60)"
    }

    private var cover: some View {
        SensitiveCover {
            isRevealed = true
            RevealedContent.shared.revealMedia(attachments.map(\.id))
        }
    }

    private var hiddenNotice: some View {
        HStack(spacing: AlohaMetrics.space2) {
            Image(systemName: AlohaSymbol.sensitive)
            Text(
                "Media hidden by your settings", bundle: .module, comment: "hide_all policy notice"
            )
            .font(.footnote)
        }
        .foregroundStyle(palette.secondaryLabel)
        .padding(.vertical, AlohaMetrics.space2)
    }
}

/// The cover over a sensitive post's pictures, one tap from showing them:
/// the media grid's, and a link card's preview image's (`LinkCardView`).
struct SensitiveCover: View {
    @Environment(\.alohaPalette) private var palette

    let onReveal: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            VStack(spacing: AlohaMetrics.space2) {
                Image(systemName: AlohaSymbol.sensitive)
                    .font(.title2)
                Text("Sensitive content", bundle: .module, comment: "Cover over sensitive media")
                    .font(.subheadline.weight(.medium))
                Text(
                    "Tap to show", bundle: .module,
                    comment: "Cover over sensitive media, action hint"
                )
                .font(.caption)
                .foregroundStyle(palette.secondaryLabel)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeOut(duration: 0.2)) { onReveal() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(
                "Sensitive content. Double-tap to show.", bundle: .module, comment: "Accessibility")
        )
        .accessibilityAddTraits(.isButton)
    }
}

/// One picture standing for a post's media — a collection's square, a quote's
/// strip — under the reading policy `MediaGrid` keeps: covered when the post
/// is sensitive and the reader has not chosen to see everything, and not
/// drawn at all, not even its blurhash, under `hide_all`. Nothing reveals it
/// here; opening the post, where the grid is, is what that takes.
struct SensitiveThumbnail: View {
    @Environment(\.alohaPalette) private var palette

    let attachment: MediaAttachment?
    let isSensitive: Bool
    let policy: SensitiveMediaPolicy

    private var isCovered: Bool { isSensitive && !policy.allowsAutomaticReveal }
    private var isWithheld: Bool { isCovered && !policy.drawsAtAll }

    var body: some View {
        RemoteImage(
            url: isWithheld ? nil : attachment?.displayImageURL,
            blurhash: isWithheld ? nil : attachment?.blurhash,
            accessibilityText: isCovered ? nil : attachment?.description
        )
        .overlay {
            if isCovered {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    Image(systemName: AlohaSymbol.sensitive)
                        .font(.title3)
                        .foregroundStyle(palette.secondaryLabel)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                    Text(
                        "Sensitive content", bundle: .module, comment: "Cover over sensitive media")
                )
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var timelinePreviewHeight = MediaGrid.timelineRowHeightLimit
}
