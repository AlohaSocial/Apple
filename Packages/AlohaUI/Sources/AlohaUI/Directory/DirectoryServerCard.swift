// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaNetwork
import SwiftUI

/// One server in the Aloha Directory's list.
struct DirectoryServerCard: View {
    @Environment(\.alohaPalette) private var palette
    let server: DirectoryServer
    let isSuggested: Bool
    let isAsking: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            if isSuggested {
                Text("Suggested", bundle: .module, comment: "Aloha Directory: the first choice")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.onAccent)
                    .padding(.horizontal, AlohaMetrics.space2)
                    .padding(.vertical, 2)
                    .background(palette.accent, in: Capsule())
            }
            DirectoryServerHeading(server: server)
            if !server.summary.isEmpty {
                Text(verbatim: server.summary)
                    .font(.subheadline)
                    .foregroundStyle(palette.label)
            }
            DirectoryServerFacts(server: server)
            if isAsking {
                HStack(spacing: AlohaMetrics.space2) {
                    ProgressView().controlSize(.small)
                    Text(
                        "Checking for a free place…", bundle: .module,
                        comment: "Aloha Directory: asking the chosen server"
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .padding(AlohaMetrics.space4)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .unifiedGlass(
            .regular,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
        )
        .contentShape(Rectangle())
    }
}

/// A server's initial, name and address.
struct DirectoryServerHeading: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let server: DirectoryServer

    var body: some View {
        HStack(spacing: AlohaMetrics.space3) {
            // Beside text of an accessibility size there is no room for it,
            // and it says nothing the name does not.
            if !dynamicTypeSize.isAccessibilitySize {
                Text(verbatim: server.name.prefix(1).uppercased())
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(
                        Monogram.colour(for: server.domain, lightness: 0.38),
                        in: RoundedRectangle(
                            cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                    )
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: server.name)
                    .font(.headline)
                    .foregroundStyle(palette.label)
                Text(verbatim: server.domain)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
            }
        }
    }
}

/// Bluesky, how to join, languages and country, a line each, so that they
/// wrap instead of being cut off at large text sizes.
struct DirectoryServerFacts: View {
    @Environment(\.alohaPalette) private var palette
    let server: DirectoryServer

    var body: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            fact(
                Text(verbatim: server.blueskyText),
                symbol: server.supportsBluesky ? "checkmark.circle" : "minus.circle")
            if !server.joiningText.isEmpty {
                fact(
                    Text(verbatim: server.joiningText),
                    symbol: server.canBeJoined ? "person.badge.plus" : "person.slash")
            }
            if let languages = server.languagesText() {
                fact(Text(verbatim: languages), symbol: "character.bubble")
                    .accessibilityLabel(
                        Text(
                            "Languages: \(languages)", bundle: .module,
                            comment: "Aloha Directory, spoken; the argument is a list of languages")
                    )
            }
            if let country = server.countryText() {
                fact(Text(verbatim: country), symbol: "mappin.and.ellipse")
                    .accessibilityLabel(
                        Text(
                            "Hosted in: \(country)", bundle: .module,
                            comment: "Aloha Directory, spoken; the argument is a country"))
            }
        }
    }

    private func fact(_ text: Text, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AlohaMetrics.space2) {
            Image(systemName: symbol)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            text
        }
        .font(.footnote)
        .foregroundStyle(palette.secondaryLabel)
        .accessibilityElement(children: .combine)
    }
}
