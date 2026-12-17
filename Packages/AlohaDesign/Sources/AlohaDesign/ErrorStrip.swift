// SPDX-License-Identifier: MIT

import SwiftUI

/// One error strip for every list in the app.
///
/// Twenty-one screens had grown their own copy — three of them differently
/// wrong: one ignored the retry, one had the message but no action, one grew
/// an unreadable caption. A message the reader can do something about is the
/// only kind worth showing, and it should look the same everywhere (docs/05
/// §4).
///
/// The same failure on a screen that has nothing else to show — a profile, a
/// video, a picker that never filled — is the `.placeholder` style: a muted
/// glyph, the plain message and a quiet "Try again" in the middle of the
/// space, where a red line at the top of an empty page read as a dead end.
public struct AlohaErrorStrip: View {
    /// Where the failure sits.
    public enum Style: Sendable {
        /// A row above content that is still there (a list, a timeline).
        case strip
        /// The whole screen failed: centred, in place of the content.
        case placeholder
    }

    @Environment(\.alohaPalette) private var palette
    @Environment(\.alohaMetrics) private var metrics

    private let message: String
    private let title: String?
    private let style: Style
    private let retryLabel: String
    /// On nil the button is hidden: a strip with nothing to press is just a
    /// line of text, and "Retry" next to a server that never comes back is a
    /// lie.
    private let retry: (() -> Void)?

    /// `retryLabel` defaults to "Retry" from this package's catalog ("Try
    /// again" for a placeholder). The default is filled in here, not in the
    /// signature, because a public default argument cannot use
    /// `Bundle.module`, which is internal. `title` is shown only by a
    /// placeholder, above the message.
    public init(
        message: String,
        title: String? = nil,
        style: Style = .strip,
        retryLabel: String? = nil,
        retry: (() -> Void)? = nil
    ) {
        self.message = message
        self.title = title
        self.style = style
        self.retryLabel =
            retryLabel
            ?? (style == .placeholder
                ? String(
                    localized: "Try again", bundle: .module,
                    comment: "Action under a screen that failed to load")
                : String(localized: "Retry", bundle: .module, comment: "Error strip action"))
        self.retry = retry
    }

    public var body: some View {
        switch style {
        case .strip: strip
        case .placeholder: placeholder
        }
    }

    private var placeholder: some View {
        VStack(spacing: AlohaMetrics.space3) {
            Image(systemName: "exclamationmark.circle")
                .font(.title2)
                .foregroundStyle(palette.tertiaryLabel)
                .accessibilityHidden(true)

            VStack(spacing: AlohaMetrics.space1) {
                if let title {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(palette.label)
                }
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)

            if let retry {
                Button(action: retry) {
                    Text(retryLabel)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(palette.secondaryLabel)
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.vertical, AlohaMetrics.space6)
        .padding(.horizontal, AlohaMetrics.space4)
    }

    private var strip: some View {
        HStack(spacing: AlohaMetrics.space2) {
            Image(systemName: AlohaSymbol.warning)
                .accessibilityHidden(true)

            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: AlohaMetrics.space2)

            if let retry {
                Button(action: retry) {
                    Text(retryLabel)
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
            }
        }
        .foregroundStyle(palette.destructive)
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.vertical, AlohaMetrics.space2)
        .background(
            palette.surfaceRaised,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
        )
        // The strip states what is wrong; it does not also shout twice.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(message))
    }
}

#Preview {
    VStack(spacing: 16) {
        AlohaErrorStrip(message: "The timeline could not be loaded.") {
            print("retry")
        }
        AlohaErrorStrip(message: "This cannot be retried from here.")
        AlohaErrorStrip(
            message: "The server didn't answer.", title: "Couldn't load this profile",
            style: .placeholder
        ) {
            print("retry")
        }
    }
    .padding()
}
