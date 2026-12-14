// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// The applications holding a key to your account, and the door out.
public struct AuthorizedAppsView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.openURL) private var openURL

    private let session: AccountSession

    @State private var apps: [AuthorizedApp] = []
    @State private var isLoading = true
    @State private var revoking: AuthorizedApp?
    @State private var errorMessage: String?
    @State private var loadID = UUID()
    @State private var pendingRevocation: String?

    public init(session: AccountSession) {
        self.session = session
    }

    public var body: some View {
        List {
            if let errorMessage {
                errorRow(errorMessage)
            }

            ForEach(apps) { app in
                row(app)
            }

            if apps.isEmpty && !isLoading && errorMessage == nil {
                ContentUnavailableView {
                    Text("No apps", bundle: .module, comment: "Empty authorized apps")
                } description: {
                    Text(
                        "No authorized applications were returned by your server.",
                        bundle: .module, comment: "Empty authorized apps detail")
                }
            }
        }
        .alohaGround(palette)
        .navigationTitle(Text("Authorized apps", bundle: .module, comment: "Screen title"))
        .overlay {
            if isLoading && apps.isEmpty {
                SkeletonListRow(text: 3)
            }
        }
        .task { await load() }
        .alohaRefreshable { await load() }
        .confirmationDialog(
            revoking.map {
                Text(
                    "Sign \($0.name) out?", bundle: .module,
                    comment: "Revoke app confirmation title")
            }
                ?? Text(verbatim: ""),
            isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }),
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                if let app = revoking { Task { await revoke(app) } }
                revoking = nil
            } label: {
                Text("Revoke access", bundle: .module, comment: "Revoke app action")
            }
            Button(role: .cancel) {
                revoking = nil
            } label: {
                Text("Cancel", bundle: .module, comment: "Revoke app action")
            }
        } message: {
            Text(
                "This app will lose access to your account. You can authorize it again by signing in.",
                bundle: .module, comment: "Revoke app confirmation detail")
        }
    }

    private func errorRow(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Label(message, systemImage: AlohaSymbol.warning)
                .font(.footnote)
                .foregroundStyle(palette.destructive)
            Button {
                Task { await load() }
            } label: {
                Text("Retry", bundle: .module, comment: "Authorized apps retry action")
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .disabled(isLoading || pendingRevocation != nil)
        }
    }

    private func row(_ app: AuthorizedApp) -> some View {
        HStack(alignment: .top, spacing: AlohaMetrics.space3) {
            Image(systemName: "iphone.and.arrow.forward")
                .font(.title3)
                .foregroundStyle(palette.accent)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                Text(
                    app.name.isEmpty
                        ? String(
                            localized: "Unnamed app", bundle: .module, comment: "App without a name"
                        ) : app.name
                )
                .font(AlohaType.name)
                if let website = app.website {
                    // Whoever registered the app wrote this address.
                    Button {
                        LinkOpening.open(website, with: openURL)
                    } label: {
                        Text(website.host() ?? website.absoluteString)
                            .font(AlohaType.meta)
                            .lineLimit(1)
                    }
                    .buttonStyle(.borderless)
                }
                if let signedIn = app.signedIn ?? app.createdAt {
                    Text(
                        "Signed in \(signedIn, format: .relative(presentation: .named))",
                        bundle: .module, comment: "Authorized app sign-in time"
                    )
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.secondaryLabel)
                }
                if let lastUsed = app.lastUsedAt {
                    Text(
                        "Last used \(lastUsed, format: .relative(presentation: .named))",
                        bundle: .module, comment: "Authorized app last use"
                    )
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.secondaryLabel)
                }
                if !app.scopes.isEmpty {
                    Text(app.scopes.joined(separator: " · "))
                        .font(AlohaType.micro)
                        .foregroundStyle(palette.tertiaryLabel)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            Button(role: .destructive) {
                revoking = app
            } label: {
                if pendingRevocation == app.id {
                    ProgressView()
                } else {
                    Text("Revoke", bundle: .module, comment: "Authorized app action")
                        .font(.footnote.weight(.semibold))
                }
            }
            .buttonStyle(.bordered)
            .disabled(isLoading || pendingRevocation != nil)
            .accessibilityLabel(
                Text("Revoke \(app.name)", bundle: .module, comment: "Authorized app action"))
        }
        .padding(.vertical, AlohaMetrics.space1)
    }

    private func load() async {
        guard pendingRevocation == nil else { return }
        let request = UUID()
        loadID = request
        isLoading = true
        errorMessage = nil
        defer { if loadID == request { isLoading = false } }
        do {
            let response = try await session.client.decode(
                LossyArray<AuthorizedApp>.self, from: Endpoint.authorizedApps.all
            ).elements
            guard !Task.isCancelled, loadID == request else { return }
            apps = response
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, loadID == request else { return }
            await session.handle(error)
            guard !Task.isCancelled, loadID == request else { return }
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Authorized apps could not be loaded. Please try again.",
                    bundle: .module)
        }
    }

    private func revoke(_ app: AuthorizedApp) async {
        guard pendingRevocation == nil, apps.contains(where: { $0.id == app.id }) else { return }
        loadID = UUID()
        isLoading = false
        pendingRevocation = app.id
        errorMessage = nil
        defer { pendingRevocation = nil }
        do {
            _ = try await session.client.send(Endpoint.authorizedApps.revoke(app.id))
            apps.removeAll { $0.id == app.id }
        } catch {
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Access could not be revoked. Please try again.", bundle: .module)
        }
    }
}
