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

    public enum Tone: Sendable, Hashable {
        case failure
        case attention
    }

    public enum ActionEmphasis: Sendable, Hashable {
        case quiet
        case prominent
    }

    @Environment(\.alohaPalette) private var palette

    private let message: String
    private let title: String?
    private let style: Style
    private let tone: Tone
    private let actionEmphasis: ActionEmphasis
    private let retryLabel: String
    private let retryEnabled: Bool
    /// On nil the button is hidden: a strip with nothing to press is just a
    /// line of text, and "Retry" next to a server that never comes back is a
    /// lie.
    private let retry: (() -> Void)?

    /// `retryLabel` defaults to "Retry" from this package's catalog ("Try
    /// again" for a placeholder). The default is filled in here, not in the
    /// signature, because a public default argument cannot use
    /// `Bundle.module`, which is internal. The optional title is shown above
    /// the message in either presentation.
    public init(
        message: String,
        title: String? = nil,
        style: Style = .strip,
        tone: Tone = .failure,
        actionEmphasis: ActionEmphasis = .quiet,
        retryLabel: String? = nil,
        retryEnabled: Bool = true,
        retry: (() -> Void)? = nil
    ) {
        self.message = message
        self.title = title
        self.style = style
        self.tone = tone
        self.actionEmphasis = actionEmphasis
        self.retryEnabled = retryEnabled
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
                .foregroundStyle(toneColor)
                .accessibilityHidden(true)

            VStack(spacing: AlohaMetrics.space1) {
                if let title {
                    Text(verbatim: title)
                        .font(.headline)
                        .foregroundStyle(palette.label)
                }
                Text(verbatim: message)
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
                .disabled(!retryEnabled)
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .padding(.vertical, AlohaMetrics.space6)
        .padding(.horizontal, AlohaMetrics.space4)
    }

    private var strip: some View {
        ViewThatFits(in: .horizontal) {
            horizontalStrip
            verticalStrip
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.vertical, AlohaMetrics.space3)
        .frame(maxWidth: 680)
        .background(
            palette.surfaceRaised,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
                .strokeBorder(toneColor.opacity(0.18), lineWidth: 1)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var horizontalStrip: some View {
        HStack(alignment: .top, spacing: AlohaMetrics.space3) {
            icon
            messageContent
                .frame(minWidth: 132, maxWidth: .infinity, alignment: .leading)
            if retry != nil { actionButton }
        }
    }

    private var verticalStrip: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            HStack(alignment: .top, spacing: AlohaMetrics.space3) {
                icon
                messageContent
            }
            if retry != nil {
                HStack {
                    Spacer(minLength: 0)
                    actionButton
                }
            }
        }
    }

    private var icon: some View {
        Image(
            systemName: tone == .attention ? "exclamationmark.triangle.fill" : AlohaSymbol.warning
        )
        .font(.body.weight(.semibold))
        .foregroundStyle(toneColor)
        .frame(width: 28, height: 28)
        .background(toneColor.opacity(0.12), in: Circle())
        .accessibilityHidden(true)
    }

    private var messageContent: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            if let title {
                Text(verbatim: title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.label)
            }
            Text(verbatim: message)
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var actionButton: some View {
        if let retry {
            if actionEmphasis == .prominent {
                Button(action: retry) {
                    Text(verbatim: retryLabel)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.alohaProminentCompact)
                .controlSize(.small)
                .disabled(!retryEnabled)
                .accessibilityHint(Text(message))
            } else {
                Button(action: retry) {
                    Text(verbatim: retryLabel)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(palette.accent)
                .disabled(!retryEnabled)
                .accessibilityHint(Text(message))
            }
        }
    }

    private var toneColor: Color {
        tone == .attention ? palette.accent : palette.destructive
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
        AlohaErrorStrip(
            message: "Your posts are still here. Sign in again to refresh.",
            title: "Your sign-in has expired", tone: .attention,
            actionEmphasis: .prominent, retryLabel: "Sign in"
        ) {
            print("sign in")
        }
    }
    .padding()
}
