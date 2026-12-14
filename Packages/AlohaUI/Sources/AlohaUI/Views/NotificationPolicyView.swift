// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// The notification policy screen: five for_* rows with Accept/Filter/Drop,
/// plus a link to the filtered-notifications inbox.
public struct NotificationPolicyView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.alohaMetrics) private var metrics
    @Environment(\.dismiss) private var dismiss

    private let session: AccountSession

    @State private var policy: NotificationPolicy?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var updatingIDs: Set<String> = []

    public init(session: AccountSession) {
        self.session = session
    }

    public var body: some View {
        List {
            if let errorMessage {
                errorStrip(errorMessage)
            }

            if let policy {
                if policy.notice {
                    noticeSection
                }

                Section {
                    policyRow(
                        key: "for_not_following",
                        title: Text(
                            "People you don't follow", bundle: .module, comment: "Policy row"),
                        policy: policy)
                    policyRow(
                        key: "for_not_followers",
                        title: Text(
                            "People who don't follow you", bundle: .module, comment: "Policy row"),
                        policy: policy)
                    policyRow(
                        key: "for_new_accounts",
                        title: Text("New accounts", bundle: .module, comment: "Policy row"),
                        policy: policy)
                    policyRow(
                        key: "for_private_mentions",
                        title: Text(
                            "Unsolicited private mentions", bundle: .module, comment: "Policy row"),
                        policy: policy)
                    policyRow(
                        key: "for_limited_accounts",
                        title: Text("Limited accounts", bundle: .module, comment: "Policy row"),
                        policy: policy)
                } footer: {
                    Text(
                        "Mentions from people you don't follow, new accounts and limited accounts are the most common sources of unwanted attention. Setting them to \"Filter\" sends them to the Filtered activities screen instead of your inbox.",
                        bundle: .module, comment: "Notification policy explanation")

                    // docs/05 §6: on Nextcloud Social `drop` behaves as
                    // `filter` — the server has no fourth action. Saying so is
                    // not a footnote to hide behind; a person who picked "Drop"
                    // and later finds the message held in the inbox has been
                    // lied to, however politely.
                    if session.capabilities.isNextcloudSocial {
                        Text(
                            "On this server \"Drop\" holds messages out of your inbox the same way \"Filter\" does — there is no way to refuse them outright, and they are never sent back to their sender.",
                            bundle: .module, comment: "Notification policy drop footnote")
                    }
                }

                if let summary = policy.summary,
                    summary.pendingRequestsCount > 0
                {
                    Section {
                        NavigationLink(value: Route.notificationRequests) {
                            HStack {
                                Image(systemName: "line.3.horizontal.decrease.circle")
                                Text(
                                    "Filtered activities",
                                    bundle: .module, comment: "Filtered notifications section")
                                Spacer()
                                Text(verbatim: "\(summary.pendingRequestsCount)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .accessibilityLabel(
                            Text(
                                "Filtered activities: \(summary.pendingRequestsCount) waiting",
                                bundle: .module, comment: "Filtered count"))
                    }
                }

                Section {
                    NavigationLink(value: Route.notificationRequests) {
                        Label {
                            Text(
                                "Open filtered activities", bundle: .module,
                                comment: "Policy action")
                        } icon: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                        }
                    }
                    if session.capabilities.isNextcloudSocial {
                        NavigationLink {
                            AllowedSendersView(session: session)
                        } label: {
                            Label {
                                Text(
                                    "Always let through", bundle: .module, comment: "Policy action")
                            } icon: {
                                Image(systemName: "person.badge.shield.checkmark")
                            }
                        }
                    }
                }
            } else {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
        }
        .alohaGround(palette)
        .navigationTitle(Text("Activity policy", bundle: .module, comment: "Screen title"))
        .task { await load() }
    }

    /// Aloha Social's one-time pointer to this screen, for an account from
    /// before new accounts started calm (`notice` on the policy).
    private var noticeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Text(
                    "You decide who reaches you", bundle: .module,
                    comment: "Notification policy notice title"
                )
                .font(.headline)
                Text(
                    "Activities from people you don't know can wait in Filtered activities instead of your inbox. New accounts start this way; yours can too.",
                    bundle: .module, comment: "Notification policy notice detail"
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                Button {
                    Task { await dismissNotice() }
                } label: {
                    Text(
                        "Got it", bundle: .module, comment: "Dismiss the notification policy notice"
                    )
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, AlohaMetrics.space1)
        }
    }

    private func dismissNotice() async {
        policy?.notice = false
        do {
            let answer = try await session.client.decode(
                NotificationPolicy.self, from: .notificationInbox.dismissPolicyNotice)
            policy = answer
        } catch {
            await session.handle(error)
        }
    }

    /// One decision row.
    ///
    /// The key is the server's own raw key — `for_not_following` and its four
    /// siblings — which is both the in-flight guard's identity and the field
    /// the model writes to. No key paths: the compiler infers a key-path
    /// literal inside a view builder as an existential, which then cannot be
    /// passed where a concrete one is expected.
    private func policyRow(
        key: String,
        title: Text,
        policy: NotificationPolicy
    ) -> some View {
        let isUpdating = updatingIDs.contains(key)
        return Picker(
            selection: Binding(
                get: { policy.decision(for: key) },
                set: { newValue in
                    guard !isUpdating else { return }
                    Task { await update(key: key, value: newValue) }
                })
        ) {
            ForEach(NotificationPolicy.Decision.allCases.filter { !$0.isUnknown }, id: \.self) {
                decision in
                decisionTitle(decision).tag(decision)
            }
        } label: {
            title
        }
        .disabled(isUpdating)
    }

    /// The three decisions, each with a translator comment: a localised key
    /// cannot be built from the server's raw value, and "accept" is a word a
    /// translator wants context for.
    private func decisionTitle(_ decision: NotificationPolicy.Decision) -> Text {
        switch decision {
        case .accept:
            Text(
                "Accept", bundle: .module,
                comment: "Notification policy decision: mention reaches the inbox")
        case .filter:
            Text(
                "Filter", bundle: .module,
                comment: "Notification policy decision: held in the requests inbox")
        case .drop:
            Text(
                "Drop", bundle: .module,
                comment: "Notification policy decision: discarded by the server")
        case .unknownCase:
            // A state from a newer server than the app: named, not blank, and
            // never offered for sending.
            Text(
                "Unknown", bundle: .module,
                comment: "Notification policy decision the app does not know")
        }
    }

    private func update(key: String, value: NotificationPolicy.Decision) async {
        guard var policy, !updatingIDs.contains(key) else { return }
        updatingIDs.insert(key)
        defer { updatingIDs.remove(key) }
        policy.setDecision(key, to: value)
        let useV2 = session.capabilities.notificationPolicy
        let endpoint = Endpoint.notifications.updatePolicy(v2: useV2, policy: policy)
        do {
            _ = try await session.client.send(endpoint)
            // Saving the policy puts the notice away on the server too.
            policy.notice = false
            self.policy = policy
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        let useV2 = session.capabilities.notificationPolicy
        do {
            let result = try await session.client.decode(
                NotificationPolicy.self, from: Endpoint.notifications.policy(v2: useV2))
            policy = result
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func errorStrip(_ message: String) -> some View {
        AlohaErrorStrip(message: message) {
            Task { await load() }
        }
    }
}
