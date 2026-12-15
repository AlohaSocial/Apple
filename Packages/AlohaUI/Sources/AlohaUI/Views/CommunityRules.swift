// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// The terms Guideline 1.2 requires an app to have agreed to before it shows
/// user-generated content from servers it does not control (docs/11 §1.5).
///
/// The agreement is the sign-in screen's Continue, under a line that links to
/// the rules; this only remembers which version was agreed to, and when.
public enum TermsGate {
    public static let currentVersion = 1
    private static let acceptedKey = "aloha.acceptedTermsVersion"

    public static var hasAccepted: Bool {
        UserDefaults.standard.integer(forKey: acceptedKey) >= currentVersion
    }

    public static func recordAcceptance() {
        UserDefaults.standard.set(currentVersion, forKey: acceptedKey)
        UserDefaults.standard.set(Date(), forKey: "aloha.acceptedTermsAt")
    }
}

/// The community rules, to read: the sign-in screen's "community rules" link
/// opens this. There is nothing to accept here — continuing on the sign-in
/// screen is the agreement.
///
/// A form of four paragraphs read as paperwork. The rules are cards, each one
/// a promise with a glyph beside it.
struct CommunityRulesView: View {
    @Environment(\.alohaPalette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AlohaMetrics.space4) {
                Text(
                    "Aloha Social shows posts from servers across the fediverse. Those servers are run by other people, and this app does not control what they publish.",
                    bundle: .module, comment: "Terms gate explanation"
                )
                .font(.subheadline)
                .foregroundStyle(palette.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)

                VStack(spacing: AlohaMetrics.space2) {
                    rule(
                        symbol: "hand.raised.slash",
                        title: Text("No abuse, ever", bundle: .module, comment: "Terms rule title"),
                        text: Text(
                            "There is zero tolerance for objectionable content and abusive behavior.",
                            bundle: .module, comment: "Terms rule"))
                    rule(
                        symbol: AlohaSymbol.report,
                        title: Text(
                            "You are in control", bundle: .module, comment: "Terms rule title"),
                        text: Text(
                            "Report any post or account, and block or mute anyone, from anywhere in the app.",
                            bundle: .module, comment: "Terms rule"))
                    rule(
                        symbol: "checkmark.shield",
                        title: Text(
                            "Moderators, not magic", bundle: .module, comment: "Terms rule title"),
                        text: Text(
                            "Reports go to your server's moderators, and optionally to the poster's server too.",
                            bundle: .module, comment: "Terms rule"))
                    rule(
                        symbol: "person.crop.circle.badge.xmark",
                        title: Text(
                            "Gone means gone", bundle: .module, comment: "Terms rule title"),
                        text: Text(
                            "Accounts that abuse other people are removed from your view as soon as you block them.",
                            bundle: .module, comment: "Terms rule"))
                }

                Text(
                    "By continuing you agree to use Aloha Social without posting or promoting objectionable content, and to accept that other people's servers set their own rules.",
                    bundle: .module, comment: "Terms agreement"
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(AlohaMetrics.space5)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("community-rules")
        .background(palette.background.ignoresSafeArea())
        .navigationTitle(
            Text("Community rules", bundle: .module, comment: "Community rules sheet title")
        )
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func rule(symbol: String, title: Text, text: Text) -> some View {
        HStack(alignment: .top, spacing: AlohaMetrics.space3) {
            Image(systemName: symbol)
                .font(.body.weight(.medium))
                .foregroundStyle(palette.accent)
                .frame(width: 26)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                title
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.label)
                text
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(AlohaMetrics.space3)
        .background(
            palette.surfaceRaised,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }
}
