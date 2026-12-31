// SPDX-License-Identifier: MIT

import AlohaDesign
import SwiftUI

/// What this is, and three ways to start (docs/03 §8).
struct WelcomePage: View {
    @Environment(\.alohaPalette) private var palette
    let open: (SignInView.Page) -> Void

    private static let hosting = URL(string: "https://aloha.social/docs/admin/")!

    var body: some View {
        CentredColumn(maxWidth: 420) {
            VStack(spacing: AlohaMetrics.space3) {
                AlohaLogoMark(size: 64)
                Text(
                    "A calmer and better social network", bundle: .module,
                    comment: "First screen headline"
                )
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.label)
                .accessibilityAddTraits(.isHeader)
                Text(
                    "A client for the social web", bundle: .module,
                    comment: "First screen, under the headline"
                )
                .font(.headline)
                .foregroundStyle(palette.secondaryLabel)
                Text(
                    "Your account lives on a server, and all the servers are connected: from any of them you can follow and talk to people on all the others.",
                    bundle: .module, comment: "First screen explanation"
                )
                .font(.subheadline)
                .foregroundStyle(palette.secondaryLabel)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: AlohaMetrics.space3) {
                Button {
                    open(.signIn)
                } label: {
                    ChoiceCard(symbol: "person.crop.circle") {
                        Text("I have an account", bundle: .module, comment: "First screen choice")
                    } detail: {
                        Text(
                            "Sign in to your Aloha Social or Mastodon server.", bundle: .module,
                            comment: "First screen choice, detail")
                    }
                }
                .accessibilityIdentifier("welcome-sign-in")

                Button {
                    open(.find)
                } label: {
                    ChoiceCard(symbol: "magnifyingglass") {
                        Text(
                            "Find a server with free accounts", bundle: .module,
                            comment: "First screen choice")
                    } detail: {
                        Text(
                            "No account yet? See who offers one, and pick a server you like.",
                            bundle: .module, comment: "First screen choice, detail")
                    }
                }
                .accessibilityIdentifier("welcome-find-server")

                Link(destination: Self.hosting) {
                    ChoiceCard(symbol: "house", leadsOut: true) {
                        Text("Run your own server", bundle: .module, comment: "First screen choice")
                    } detail: {
                        Text(
                            "Read how to host Aloha Social yourself.", bundle: .module,
                            comment: "First screen choice, detail")
                    }
                }
                .accessibilityIdentifier("welcome-run-server")
            }
            .buttonStyle(.alohaPress)
        }
    }
}

/// One of a few ways to go on: what it is, and a line about it. The label of
/// a button or a link, whose target is the whole card.
struct ChoiceCard<Title: View, Detail: View>: View {
    @Environment(\.alohaPalette) private var palette
    var symbol: String?
    /// Whether it opens the browser rather than another page of the app.
    var leadsOut = false
    @ViewBuilder let title: Title
    @ViewBuilder let detail: Detail

    var body: some View {
        HStack(spacing: AlohaMetrics.space3) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(palette.accent)
                    .frame(width: 28)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                title
                    .font(.headline)
                    .foregroundStyle(palette.label)
                detail
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryLabel)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: leadsOut ? "arrow.up.forward" : "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.tertiaryLabel)
                .accessibilityHidden(true)
        }
        .padding(AlohaMetrics.space4)
        .background(palette.surfaceRaised, in: shape)
        .overlay(shape.strokeBorder(palette.separator.opacity(0.6), lineWidth: 0.5))
        .contentShape(shape)
        #if os(iOS) || os(visionOS)
            .contentShape(.hoverEffect, shape)
            .hoverEffect(.highlight)
        #endif
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous)
    }
}

/// The shape of every page here: one column with room around it, in the
/// middle of the window, scrolling where it does not fit.
struct CentredColumn<Content: View>: View {
    @Environment(\.alohaPalette) private var palette
    var maxWidth: Double = 360
    var alignment: Alignment = .center
    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: AlohaMetrics.space5) { content }
                    .frame(maxWidth: maxWidth)
                    .padding(.horizontal, AlohaMetrics.space5)
                    .padding(.vertical, AlohaMetrics.space6)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height, alignment: alignment)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            // Unavailable on visionOS, where there is no keyboard over the
            // content to dismiss.
            #if !os(visionOS)
                .scrollDismissesKeyboard(.interactively)
            #endif
        }
        .background(palette.background.ignoresSafeArea())
    }
}
