// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaNetwork
import SwiftUI

/// The servers with free accounts, from the Aloha Directory (docs/03 §8).
///
/// The names and descriptions are other people's words: shown as they are,
/// never as markup.
struct FindServerPage: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(AppEnvironment.self) private var environment
    let finder: ServerFinder
    let open: (DirectoryServer) -> Void

    private static let mastodonServers = URL(string: "https://joinmastodon.org/servers")!

    var body: some View {
        CentredColumn(maxWidth: 480, alignment: .top) {
            Text(
                "Pick a server and create your account there. You can follow people on every other server from it, and move to another one later.",
                bundle: .module, comment: "Servers with free accounts, explanation"
            )
            .font(.subheadline)
            .foregroundStyle(palette.secondaryLabel)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            servers

            VStack(spacing: 0) {
                Link(destination: ServerDirectory.website) {
                    Text(
                        "Open the Aloha Directory", bundle: .module,
                        comment: "Sign-in help link to directory.aloha.social")
                }
                .modifier(TertiaryAction(isEmphasised: true))
                .accessibilityIdentifier("sign-in-find-aloha-server")

                Link(destination: Self.mastodonServers) {
                    Text(
                        "Find a Mastodon server", bundle: .module,
                        comment: "Sign-in help link to joinmastodon.org/servers")
                }
                .modifier(TertiaryAction())
                .accessibilityIdentifier("sign-in-find-mastodon-server")
            }
        }
        .navigationTitle(
            Text(
                "Servers with free accounts", bundle: .module,
                comment: "Screen title: servers a newcomer can join")
        )
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await finder.loadIfNeeded(environment) }
    }

    @ViewBuilder
    private var servers: some View {
        switch finder.list {
        case .loading:
            VStack(spacing: AlohaMetrics.space2) {
                ProgressView()
                Text(
                    "Asking the Aloha Directory…", bundle: .module,
                    comment: "Shown while the list of servers loads"
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
            }
            .padding(.vertical, AlohaMetrics.space5)
        case .failed:
            VStack(spacing: AlohaMetrics.space3) {
                notice(
                    Text(
                        "The Aloha Directory could not be reached.", bundle: .module,
                        comment: "The list of servers did not load"))
                Button {
                    Task { await finder.load(environment) }
                } label: {
                    Text("Try again", bundle: .module, comment: "Retry action")
                }
                .buttonStyle(.alohaProminentCompact)
            }
        case .loaded(let servers) where servers.isEmpty:
            notice(
                Text(
                    "The Aloha Directory lists no server with free accounts right now. Please look again later.",
                    bundle: .module, comment: "The list of servers is empty"))
        case .loaded(let servers):
            LazyVStack(spacing: AlohaMetrics.space3) {
                ForEach(servers) { server in
                    Button {
                        open(server)
                    } label: {
                        ChoiceCard {
                            Text(verbatim: server.name)
                        } detail: {
                            if !server.summary.isEmpty {
                                Text(verbatim: server.summary)
                            }
                            Text(verbatim: server.facts).font(.footnote)
                        }
                    }
                    .buttonStyle(.alohaPress)
                    .accessibilityIdentifier("find-server-\(server.domain)")
                }
            }
        }
    }

    private func notice(_ text: Text) -> some View {
        text
            .font(.body)
            .foregroundStyle(palette.label)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, AlohaMetrics.space4)
            .accessibilityIdentifier("find-server-notice")
    }
}

/// One server in full: where it is, who runs it, how to reach them, its rules.
struct DirectoryServerPage: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppEnvironment.self) private var environment
    let server: DirectoryServer
    let finder: ServerFinder
    let createAccount: () -> Void

    var body: some View {
        CentredColumn(maxWidth: 480, alignment: .top) {
            about
            facts
            rules
            join
        }
        .navigationTitle(Text(verbatim: server.name))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await finder.look(at: server, environment) }
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Text(verbatim: server.name)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(palette.label)
                Text(verbatim: server.domain)
                    .font(.subheadline)
                    .foregroundStyle(palette.secondaryLabel)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            let text = server.longDescription.isEmpty ? server.summary : server.longDescription
            if !text.isEmpty {
                Text(verbatim: text)
                    .font(.body)
                    .foregroundStyle(palette.label)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
            row(
                Text("Country", bundle: .module, comment: "Server fact: where it is hosted"),
                server.hostingRegion.isEmpty
                    ? "" : DirectoryServer.regionName(server.hostingRegion))
            row(
                Text("Languages", bundle: .module, comment: "Server fact"),
                server.languageNames)
            row(
                Text("Run by", bundle: .module, comment: "Server fact: a person or organisation"),
                server.runBy)
            row(Text("Website", bundle: .module, comment: "Server fact"), server.operatorWebsite)
            contact
            row(
                Text("Free accounts", bundle: .module, comment: "Server fact: how to get one"),
                server.accountTerms)
            row(Text("Bluesky", bundle: .module, comment: "Network name"), server.blueskyText)
            row(
                Text("Minimum age", bundle: .module, comment: "Server fact"),
                server.minimumAge > 0 ? server.minimumAge.formatted() : "")
            row(
                Text("Storage", bundle: .module, comment: "Server fact: space per account"),
                server.storageText)
            row(
                Text("Moderation", bundle: .module, comment: "Server fact"),
                server.moderationText)
            row(
                Text("Terms", bundle: .module, comment: "Server fact: link to its terms of use"),
                server.termsURL)
            row(
                Text("Privacy", bundle: .module, comment: "Server fact: link to its policy"),
                server.privacyURL)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var contact: some View {
        let label = Text("Contact", bundle: .module, comment: "Server fact: who to write to")
        switch finder.answer {
        case .asking:
            fact(label) {
                Text(
                    "Asking the server…", bundle: .module,
                    comment: "Shown while a server's contact address loads")
            }
        case .silent:
            fact(label) {
                Text(
                    "The server does not answer right now.", bundle: .module,
                    comment: "Shown instead of a server's contact address")
            }
        case .answered(let outcome):
            if let email = outcome.instance.contactEmail, !email.isEmpty {
                fact(label) { Text(verbatim: email).textSelection(.enabled) }
            } else if let account = outcome.instance.contactAccount {
                row(label, "@" + account.acct)
            }
        }
    }

    /// The server's own rules, today's; the directory's copy until it answers.
    private var currentRules: [String] {
        if case .answered(let outcome) = finder.answer, !outcome.instance.rules.isEmpty {
            return outcome.instance.rules.map(\.text)
        }
        return server.rules
    }

    @ViewBuilder
    private var rules: some View {
        let rules = currentRules
        if !rules.isEmpty {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Text("Rules", bundle: .module, comment: "Server info section")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                ForEach(Array(rules.enumerated()), id: \.offset) { index, rule in
                    Text(verbatim: "\((index + 1).formatted()). \(rule)")
                        .font(.subheadline)
                }
            }
            .foregroundStyle(palette.label)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var isClosed: Bool {
        guard case .answered(let outcome) = finder.answer else { return false }
        return outcome.signUpPage == nil
    }

    @ViewBuilder
    private var join: some View {
        if isClosed {
            Text(
                "This server is not taking new people right now.", bundle: .module,
                comment: "Instead of the button that creates an account"
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.label)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("find-server-closed")
        } else {
            VStack(spacing: AlohaMetrics.space2) {
                Button(action: createAccount) {
                    Text(
                        "Create an account here", bundle: .module,
                        comment: "Opens the sign-up page of the server being shown"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.alohaProminent)
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("find-server-create-account")
                CommunityRulesLine()
            }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ label: Text, _ value: String) -> some View {
        if !value.isEmpty {
            fact(label) { Text(verbatim: value) }
        }
    }

    /// A page elsewhere: the whole line is the link, and it says where it
    /// leads.
    @ViewBuilder
    private func row(_ label: Text, _ page: URL?) -> some View {
        if let page {
            let place = page.host() ?? page.absoluteString
            Link(destination: page) {
                fact(label) {
                    Text(verbatim: place).foregroundStyle(palette.accent)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(Text(verbatim: place))
        }
    }

    /// Label and value side by side, or one over the other where the text is
    /// too large for two columns.
    private func fact(_ label: Text, @ViewBuilder value: () -> some View) -> some View {
        let isStacked = dynamicTypeSize.isAccessibilitySize
        let layout =
            isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AlohaMetrics.space1))
            : AnyLayout(
                HStackLayout(alignment: .firstTextBaseline, spacing: AlohaMetrics.space3))
        return layout {
            label
                .foregroundStyle(palette.secondaryLabel)
                .frame(width: isStacked ? nil : 116, alignment: .leading)
            value()
                .foregroundStyle(palette.label)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
