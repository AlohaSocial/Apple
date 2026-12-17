// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

/// What tapping an activity that is not about a post opens. The list decides
/// it once, for a tap, a click and the keyboard's Return alike.
enum ActivityTarget: Equatable {
    case status(Status)
    case profile(Account)
    /// "Your year", on the year the notification announced.
    case annualReport(year: Int?)
    case moderationWarning(AccountWarning?)
    case severedRelationships(RelationshipSeveranceEvent?)
    /// An administrator's report, or the list of them where the notification
    /// did not say which.
    case moderationReport(id: String?)
    case nothing

    /// - Parameter account: the first person the activity names.
    static func resolve(
        kind: NotificationKind, status: Status?, account: Account?,
        details: NotificationDetails
    ) -> ActivityTarget {
        switch kind {
        case .annualReport:
            return .annualReport(year: details.annualReport?.year)
        case .moderationWarning:
            return .moderationWarning(details.moderationWarning)
        case .severedRelationships:
            return .severedRelationships(details.event)
        case .adminReport:
            return .moderationReport(id: details.report?.id)
        default:
            if let status { return .status(status) }
            if let account { return .profile(account) }
            return .nothing
        }
    }
}

/// Where the list pushes a screen of its own rather than a `Route`: the year
/// and the report carry what the route has no room for.
enum ActivityDestination: Hashable {
    case annualReport(year: Int?)
    case moderationReport(id: String)
    case moderationReports
}

/// The sheets the list raises for a warning and for lost follows.
enum ActivitySheet: Identifiable {
    case moderationWarning(AccountWarning?)
    case severedRelationships(RelationshipSeveranceEvent?)

    var id: String {
        switch self {
        case .moderationWarning(let warning): "warning-\(warning?.id ?? "")"
        case .severedRelationships(let event): "severed-\(event?.id ?? "")"
        }
    }
}

/// Where a follow request in the list stands.
enum FollowRequestAnswer: Equatable {
    case sending
    case accepted
    case declined
}

/// Accept and Decline under a follow request, small and quiet, and what was
/// answered once it has been. The same words as Follow requests.
struct FollowRequestButtons: View {
    @Environment(\.alohaPalette) private var palette

    let name: String
    let answer: FollowRequestAnswer?
    let onAnswer: (Bool) -> Void

    var body: some View {
        HStack(spacing: AlohaMetrics.space2) {
            switch answer {
            case .accepted:
                Label {
                    Text("Accepted", bundle: .module, comment: "Follow request answered")
                } icon: {
                    Image(systemName: "checkmark")
                }
                .font(.caption)
                .foregroundStyle(palette.secondaryLabel)
            case .declined:
                Label {
                    Text("Declined", bundle: .module, comment: "Follow request answered")
                } icon: {
                    Image(systemName: "xmark")
                }
                .font(.caption)
                .foregroundStyle(palette.secondaryLabel)
            case .sending, nil:
                Button {
                    onAnswer(true)
                } label: {
                    Text("Accept", bundle: .module, comment: "Follow request action")
                        .foregroundStyle(palette.accent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(
                    Text(
                        "Accept \(name)", bundle: .module,
                        comment: "Accessibility label: accept a follow request"))
                Button {
                    onAnswer(false)
                } label: {
                    Text("Decline", bundle: .module, comment: "Follow request action")
                        .foregroundStyle(palette.secondaryLabel)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(
                    Text(
                        "Decline \(name)", bundle: .module,
                        comment: "Accessibility label: decline a follow request"))
                if answer == .sending {
                    ProgressView().controlSize(.mini)
                }
            }
        }
        // Text buttons, not filled ones: the request is one activity among
        // many, and the answer should not shout over the rest of the list.
        // Each still has a full-height target.
        .buttonStyle(.borderless)
        .font(.footnote.weight(.semibold))
        .disabled(answer == .sending)
        .accessibilityIdentifier("follow-request-buttons")
    }
}

/// A moderator's warning: what was done, in their words, and where to
/// appeal it.
struct ModerationWarningSheet: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let warning: AccountWarning?
    /// The server's own page for the decision, where it has one.
    let appealURL: URL?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label {
                        Text(
                            NotificationSummary.actionSentence(warning?.action ?? .none)
                        )
                        .font(.subheadline.weight(.semibold))
                    } icon: {
                        Image(systemName: AlohaSymbol.warning)
                            .foregroundStyle(palette.secondaryLabel)
                    }
                    if let text = warning?.text, !text.isEmpty {
                        Text(text)
                            .font(.subheadline)
                            .foregroundStyle(palette.label)
                            .textSelection(.enabled)
                    }
                    if let date = warning?.createdAt {
                        Text(date, format: .dateTime.day().month().year())
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryLabel)
                    }
                } footer: {
                    Text(
                        "This came from the moderators of your server.", bundle: .module,
                        comment: "Moderation warning sheet footer")
                }

                if let appeal = warning?.appeal {
                    Section {
                        Text(appealState(appeal.state))
                            .font(.subheadline)
                        if !appeal.text.isEmpty {
                            Text(appeal.text)
                                .font(.footnote)
                                .foregroundStyle(palette.secondaryLabel)
                        }
                    } header: {
                        Text("Your appeal", bundle: .module, comment: "Moderation warning section")
                    }
                } else if let appealURL {
                    Section {
                        Link(destination: appealURL) {
                            Label {
                                Text(
                                    "Appeal this decision", bundle: .module,
                                    comment: "Opens the server's appeal page in the browser")
                            } icon: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                        }
                        .font(.subheadline)
                    } footer: {
                        Text(
                            "Opens your server's website.", bundle: .module,
                            comment: "Moderation warning appeal footer")
                    }
                }
            }
            .alohaGround(palette)
            .navigationTitle(
                Text("Moderation warning", bundle: .module, comment: "Sheet title")
            )
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done", bundle: .module, comment: "Sheet action")
                    }
                }
            }
        }
        .accessibilityIdentifier("moderation-warning-sheet")
    }

    private func appealState(_ state: String) -> String {
        switch state {
        case "approved":
            String(
                localized: "Your appeal was approved.", bundle: .module,
                comment: "Moderation appeal state")
        case "rejected":
            String(
                localized: "Your appeal was rejected.", bundle: .module,
                comment: "Moderation appeal state")
        default:
            String(
                localized: "Your appeal is waiting for a moderator.", bundle: .module,
                comment: "Moderation appeal state")
        }
    }

    /// Mastodon's page for one strike, `/disputes/strikes/{id}`, where the
    /// appeal is written. Only Mastodon has it: elsewhere there is no link.
    static func appealURL(
        for warning: AccountWarning?, host: String, softwareName: String
    ) -> URL? {
        guard let warning, !warning.id.isEmpty, !host.isEmpty, softwareName == "mastodon"
        else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/disputes/strikes/\(warning.id)"
        return components.url
    }
}

/// Why some follows went: a block or a suspension, and what it cost.
struct SeveredRelationshipsSheet: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    let event: RelationshipSeveranceEvent?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let event {
                        Text(NotificationSummary.severanceSentence(event))
                            .font(.subheadline)
                    }
                    Text(
                        "When a server or an account is blocked or suspended, the follows between you and them end. Following them again is not possible while the block lasts.",
                        bundle: .module, comment: "Severed relationships explanation"
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
                    if let date = event?.createdAt {
                        Text(date, format: .dateTime.day().month().year())
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryLabel)
                    }
                }
            }
            .alohaGround(palette)
            .navigationTitle(
                Text("Lost connections", bundle: .module, comment: "Sheet title")
            )
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done", bundle: .module, comment: "Sheet action")
                    }
                }
            }
        }
        .accessibilityIdentifier("severed-relationships-sheet")
    }
}
