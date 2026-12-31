// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaNetwork
import SwiftUI

/// One server of the Aloha Directory: who runs it, and the two ways on.
struct DirectoryServerView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.openURL) private var openURL
    let choice: DirectoryModel.Choice
    let onSignIn: (String) -> Void

    private var server: DirectoryServer { choice.server }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AlohaMetrics.space4) {
                DirectoryServerHeading(server: server)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                if !server.summary.isEmpty {
                    Text(verbatim: server.summary)
                        .foregroundStyle(palette.label)
                }
                DirectoryServerFacts(server: server)
                actions
                Divider()
                about
            }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 480, alignment: .leading)
            .padding(AlohaMetrics.space5)
            .frame(maxWidth: .infinity)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationTitle(Text(verbatim: server.name))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .accessibilityIdentifier("directory-server")
    }

    @ViewBuilder
    private var actions: some View {
        if choice.isOpen {
            VStack(spacing: AlohaMetrics.space3) {
                if let page = choice.signupPage {
                    Text(
                        "Your account is created on \(server.domain), in your browser. Come back here when you have it, and sign in.",
                        bundle: .module,
                        comment: "Aloha Directory; the argument is a server address"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        openURL(page)
                    } label: {
                        Text(
                            "Create an account", bundle: .module,
                            comment: "Aloha Directory: opens the server's sign-up in the browser"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .multilineTextAlignment(.center)
                    .buttonStyle(.alohaProminent)
                    .accessibilityIdentifier("directory-create-account")
                } else {
                    Text(
                        "\(server.name) doesn't say where to create an account. Its own website may help.",
                        bundle: .module, comment: "Aloha Directory; the argument is a server's name"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    onSignIn(server.domain)
                } label: {
                    Text(
                        "I already have an account", bundle: .module,
                        comment: "Aloha Directory: signs in at this server"
                    )
                    .frame(maxWidth: .infinity, minHeight: 32)
                }
                .multilineTextAlignment(.center)
                .alohaGlassButtonStyle()
                .accessibilityIdentifier("directory-sign-in")
                // Signing in from here is the same agreement as Continue on
                // the sign-in screen (docs/11 §1.5).
                NavigationLink {
                    CommunityRulesView()
                } label: {
                    CommunityRulesNote()
                }
                .buttonStyle(.borderless)
            }
        } else {
            Text(
                "This server takes no new accounts right now.", bundle: .module,
                comment: "Aloha Directory: a full or closed server"
            )
            .foregroundStyle(palette.label)
        }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            if !server.longDescription.isEmpty {
                Text(verbatim: server.longDescription)
                    .foregroundStyle(palette.label)
            }
            if let name = server.operatorName {
                Text(
                    "Run by \(name)", bundle: .module,
                    comment: "Aloha Directory; the argument is the name of a server's operator")
            }
            if let age = server.minimumAge {
                Text(
                    "For people aged \(age) and over", bundle: .module,
                    comment: "Aloha Directory; the argument is a server's minimum age")
            }
            VStack(alignment: .leading, spacing: 0) {
                if let terms = server.termsURL {
                    link(
                        terms,
                        Text(
                            "Terms of service", bundle: .module,
                            comment: "Aloha Directory: link to a server's terms"))
                }
                if let privacy = server.privacyURL {
                    link(
                        privacy,
                        Text(
                            "Privacy policy", bundle: .module,
                            comment: "Aloha Directory: link to a server's privacy policy"))
                }
            }
        }
        .foregroundStyle(palette.secondaryLabel)
    }

    private func link(_ url: URL, _ title: Text) -> some View {
        Button {
            LinkOpening.open(url, with: openURL)
        } label: {
            title
        }
        .modifier(TertiaryAction(isEmphasised: true))
        .accessibilityAddTraits(.isLink)
        .accessibilityRemoveTraits(.isButton)
    }
}
