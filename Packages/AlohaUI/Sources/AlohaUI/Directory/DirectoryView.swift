// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaNetwork
import SwiftUI

/// The Aloha Directory's servers, to choose one to join (docs/03 §9).
struct DirectoryView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: DirectoryModel

    /// Signs in at a server's address.
    private let onSignIn: (String) -> Void
    /// Goes back to the address field.
    private let onEnterAddress: () -> Void

    init(
        directory: AlohaDirectory, onSignIn: @escaping (String) -> Void,
        onEnterAddress: @escaping () -> Void
    ) {
        _model = State(initialValue: DirectoryModel(directory: directory))
        self.onSignIn = onSignIn
        self.onEnterAddress = onEnterAddress
    }

    var body: some View {
        ScrollViewReader { proxy in
            screen
                .onChange(of: model.refusal) { _, refusal in
                    guard let refusal else { return }
                    AccessibilityNotification.Announcement(refusal.message).post()
                    // It stands under a card that may end below the fold.
                    withAnimation(reduceMotion ? nil : .default) {
                        proxy.scrollTo(Self.refusalID, anchor: .bottom)
                    }
                }
        }
    }

    private static let refusalID = "refusal"

    private var screen: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                switch model.phase {
                case .loading: loading
                case .failed(let failure): failed(failure)
                case .loaded(let listing):
                    if listing.servers.isEmpty { empty } else { list(listing) }
                }
            }
            .frame(maxWidth: 560)
            .padding(AlohaMetrics.space4)
            .frame(maxWidth: .infinity)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationTitle(
            Text("Aloha Directory", bundle: .module, comment: "Title of the list of servers")
        )
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $model.choice) { choice in
            DirectoryServerView(choice: choice, onSignIn: onSignIn)
        }
        .accessibilityIdentifier("directory")
        .task { await model.load() }
        .alohaRefreshable { await model.load() }
        .onDisappear { model.stopAsking() }
    }

    // MARK: - States

    private var loading: some View {
        VStack { SkeletonListRow(block: 3) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                Text(
                    "Loading the list of servers", bundle: .module,
                    comment: "Aloha Directory, spoken while the list loads"))
    }

    private func failed(_ failure: AlohaDirectory.LoadFailure) -> some View {
        VStack(spacing: AlohaMetrics.space2) {
            AlohaErrorStrip(message: failure.message, style: .placeholder) {
                Task { await model.load() }
            }
            .accessibilityIdentifier("directory-failed")
            otherWays
        }
    }

    /// The directory is young, and an empty list is a normal answer from it.
    private var empty: some View {
        VStack(spacing: AlohaMetrics.space2) {
            EmptyStateView(
                symbol: "house",
                title: Text(
                    "No servers are listed yet.", bundle: .module,
                    comment: "Aloha Directory: an empty list"),
                message: Text(
                    "Servers appear here as they join the Aloha Directory. If you know the address of one, you can use it right away.",
                    bundle: .module, comment: "Aloha Directory: under an empty list")
            )
            .accessibilityIdentifier("directory-empty")
            otherWays
        }
    }

    @ViewBuilder
    private func list(_ listing: AlohaDirectory.Listing) -> some View {
        if let age = Self.ageText(of: listing) {
            AlohaErrorStrip(message: age, tone: .attention, retry: retry(listing))
        }

        Toggle(isOn: $model.onlyBluesky) {
            Text(
                "Works with Bluesky", bundle: .module,
                comment: "Aloha Directory: a server that supports Bluesky, and the filter for them")
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("directory-only-bluesky")

        let servers = model.servers
        let suggestion = model.suggestion(in: servers)
        if servers.isEmpty {
            Text(
                "No server in the list works with Bluesky.", bundle: .module,
                comment: "Aloha Directory: the filter leaves nothing"
            )
            .font(.callout)
            .foregroundStyle(palette.secondaryLabel)
            .padding(.vertical, AlohaMetrics.space5)
        }
        ForEach(servers) { server in
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Button {
                    Task { await model.choose(server) }
                } label: {
                    DirectoryServerCard(
                        server: server, isSuggested: server.id == suggestion,
                        isAsking: server.id == model.asking)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("directory-server-\(server.domain)")

                if let refusal = model.refusal, refusal.server.id == server.id {
                    AlohaInlineError(refusal.message)
                        .accessibilityIdentifier("directory-refusal")
                        .id(Self.refusalID)
                }
            }
        }

        otherWays
    }

    /// The website and the address field, which work whatever the list does.
    private var otherWays: some View {
        VStack(spacing: 0) {
            Button(action: onEnterAddress) {
                Text(
                    "Enter a server's address", bundle: .module,
                    comment: "Aloha Directory: back to the sign-in field")
            }
            .modifier(TertiaryAction(isEmphasised: true))
            .accessibilityIdentifier("directory-enter-address")

            Link(destination: AlohaDirectory.website) {
                Text(
                    "Open directory.aloha.social", bundle: .module,
                    comment: "Aloha Directory: link to its website")
            }
            .modifier(TertiaryAction())
            .accessibilityIdentifier("directory-website")
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - The list's age

    private func retry(_ listing: AlohaDirectory.Listing) -> (() -> Void)? {
        listing.isCurrent ? nil : { Task { await model.load() } }
    }

    private static func ageText(of listing: AlohaDirectory.Listing) -> String? {
        let date = listing.issuedAt.formatted(date: .long, time: .omitted)
        if !listing.isCurrent {
            return String(
                localized: "The list couldn't be refreshed. This one is from \(date).",
                bundle: .module, comment: "Aloha Directory; the argument is a date")
        }
        guard listing.isExpired else { return nil }
        return String(
            localized: "This list is from \(date) and may be out of date.", bundle: .module,
            comment: "Aloha Directory; the argument is a date")
    }
}
