// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// The last step of moving here, which only the old server can take: telling
/// it to move the followers. It cannot be taken back, so the server is asked
/// first whether everything is in order (`move-in/readiness`), and afterwards
/// how many followers have come. When the old server is Aloha Social too, the
/// step is started from here; on Mastodon and the like it is a form there.
struct MoveLastStepSection: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    let session: AccountSession
    /// The finished move here.
    let job: MigrationImport
    /// This account's handle, to enter on the old server.
    let handle: String

    /// `nil` until the server has answered, and with an older server that
    /// has no such route.
    @State private var readiness: MoveInReadiness?
    @State private var finishStatus: MoveInFinishStatus?
    @State private var blueskyAfterMove: BlueskyAfterMove = .deactivate
    @State private var isChecking = false
    @State private var isFinishing = false
    @State private var didCopy = false
    @State private var showsAnyway = false
    @State private var errorMessage: String?

    private var hasMoved: Bool {
        readiness?.moved == true || finishStatus?.status == .done
    }

    var body: some View {
        Section {
            if hasMoved {
                movedRow
            } else {
                if let readiness {
                    ForEach(MoveInCheck.all(readiness)) { check in
                        checkRow(check)
                    }
                }
                if readiness?.ready == false {
                    Text(
                        "Do not move your followers yet: this step cannot be taken back.",
                        bundle: .module, comment: "Move here last step blocked"
                    )
                    .font(.footnote.weight(.semibold))
                    DisclosureGroup(isExpanded: $showsAnyway) {
                        step
                    } label: {
                        Text(
                            "Show the step anyway", bundle: .module,
                            comment: "Move here last step disclosure")
                    }
                } else {
                    step
                }
            }
            if let errorMessage {
                AlohaInlineError(errorMessage)
            }
            if readiness != nil {
                Button {
                    Task { await check() }
                } label: {
                    Label {
                        Text("Check again", bundle: .module, comment: "Move here last step action")
                    } icon: {
                        Image(systemName: AlohaSymbol.refresh)
                    }
                }
                .disabled(isChecking)
            }
        } header: {
            Text(
                "The last step: your followers", bundle: .module,
                comment: "Move here last step section")
        } footer: {
            if !hasMoved {
                Text(
                    "It cannot be taken back, and can be repeated only after thirty days.",
                    bundle: .module, comment: "Move here last step warning")
            }
        }
        .task(id: job.id) { await check() }
        // The step is taken in the browser; what came of it shows on the way
        // back.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await check() } }
        }
    }

    private var movedRow: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            Label {
                Text(
                    "Your old account points here now, and your followers are on their way.",
                    bundle: .module, comment: "Move here last step done")
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            if let readiness, let old = readiness.oldFollowers {
                Text(
                    "Followers here so far: \(readiness.followers). Your old account still counts \(old).",
                    bundle: .module, comment: "Move here followers arrived and left"
                )
                .font(AlohaType.meta)
                .foregroundStyle(palette.secondaryLabel)
            }
        }
    }

    private func checkRow(_ check: MoveInCheck) -> some View {
        Label {
            Text(check.text)
        } icon: {
            Image(systemName: check.isMet ? "checkmark.circle.fill" : AlohaSymbol.warning)
                .foregroundStyle(check.isMet ? palette.accent : palette.destructive)
                .accessibilityLabel(
                    check.isMet
                        ? Text("All right", bundle: .module, comment: "Move here check is met")
                        : Text("Attention", bundle: .module, comment: "Move here check is not met"))
        }
        .font(.footnote)
    }

    @ViewBuilder private var step: some View {
        if job.options.finishable {
            finishHere
        } else {
            finishThere
        }
    }

    /// Mastodon has no API for this: the person fills in its form.
    @ViewBuilder private var finishThere: some View {
        if readiness?.source?.moveURL == nil {
            Text(
                "Tell your old server to move your followers here. On Mastodon that is Preferences → Account → Move to a different account; enter this handle there:",
                bundle: .module, comment: "Move here last step, the form is not known"
            )
            .font(.footnote)
        } else {
            Text(
                "Tell your old server to move your followers here: copy this handle, open the form there, paste it, type your old password and confirm.",
                bundle: .module, comment: "Move here last step, the form is linked below"
            )
            .font(.footnote)
        }
        if !handle.isEmpty {
            HStack {
                Text(verbatim: handle)
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Spacer()
                Button {
                    copyHandle()
                } label: {
                    if didCopy {
                        Text("Copied", bundle: .module, comment: "Move here handle copied")
                    } else {
                        Text("Copy", bundle: .module, comment: "Move here copy the handle")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        if let url = readiness?.source?.moveURL {
            Link(destination: url) {
                Label {
                    Text(
                        "Open the form on \(url.host() ?? "")", bundle: .module,
                        comment: "Move here last step action, with the old server's name")
                } icon: {
                    Image(systemName: "arrow.up.right.square")
                }
            }
        }
    }

    @ViewBuilder private var finishHere: some View {
        Picker(selection: $blueskyAfterMove) {
            Text("Switch it off", bundle: .module, comment: "Bluesky after a move")
                .tag(BlueskyAfterMove.deactivate)
            Text("Move it here too", bundle: .module, comment: "Bluesky after a move")
                .tag(BlueskyAfterMove.move)
            Text("Leave it as it is", bundle: .module, comment: "Bluesky after a move")
                .tag(BlueskyAfterMove.keep)
        } label: {
            Text(
                "The old account's Bluesky", bundle: .module,
                comment: "Bluesky after a move picker")
        }
        Button {
            Task { await finish() }
        } label: {
            Text(
                "Tell \(job.options.acct) to move its followers",
                bundle: .module, comment: "Move here finish action")
        }
        .disabled(isFinishing)
        if let finishStatus, [.pending, .failed].contains(finishStatus.status) {
            finishStatusRow(finishStatus)
        }
    }

    private func finishStatusRow(_ status: MoveInFinishStatus) -> some View {
        Label {
            if status.status == .pending {
                Text(
                    "Waiting for \(status.acct) to confirm the move.",
                    bundle: .module, comment: "Move here finish pending")
            } else {
                Text(
                    status.error.isEmpty
                        ? String(
                            localized: "The move did not finish.",
                            bundle: .module, comment: "Move here finish failed")
                        : status.error)
            }
        } icon: {
            Image(systemName: status.status == .failed ? AlohaSymbol.warning : "arrow.right.circle")
        }
        .font(.footnote)
        .foregroundStyle(status.status == .failed ? palette.destructive : palette.secondaryLabel)
    }

    private func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        // A failure keeps the last answer; without any, the step is described
        // in general terms.
        if let answer = try? await session.client.decode(
            MoveInReadiness.self, from: Endpoint.migration.moveInReadiness)
        {
            readiness = answer
        }
        if job.options.finishable,
            let status = try? await session.client.decode(
                MoveInFinishStatus.self, from: Endpoint.migration.moveInFinishStatus)
        {
            finishStatus = status
        }
    }

    /// The old server is asked to register this one, and the person consents
    /// there in the browser; the outcome is read back here afterwards.
    private func finish() async {
        guard !isFinishing else { return }
        isFinishing = true
        defer { isFinishing = false }
        errorMessage = nil
        do {
            let start = try await session.client.decode(
                MoveInFinishStart.self,
                from: Endpoint.migration.finishMoveIn(
                    handle: job.options.acct, bluesky: blueskyAfterMove))
            if let url = start.authorizeURL,
                ["https", "http"].contains(url.scheme?.lowercased() ?? "")
            {
                openURL(url)
            }
            finishStatus = try? await session.client.decode(
                MoveInFinishStatus.self, from: Endpoint.migration.moveInFinishStatus)
        } catch {
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "The old server could not be asked to move.",
                    bundle: .module, comment: "Move here finish failure")
        }
    }

    private func copyHandle() {
        #if canImport(UIKit)
            UIPasteboard.general.string = handle
        #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(handle, forType: .string)
        #endif
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            didCopy = false
        }
    }
}

/// One thing that has to be in order before the followers are moved.
struct MoveInCheck: Identifiable, Hashable {
    enum Kind: Hashable { case arrived, reachable, cron, alias, approvesFollowers }

    let id: Kind
    let isMet: Bool
    let text: String

    /// What a move here needs of the server, whatever the account.
    static func server(_ readiness: MoveInReadiness) -> [MoveInCheck] {
        [
            MoveInCheck(
                id: .reachable, isMet: readiness.reachable,
                text: readiness.reachable
                    ? String(
                        localized: "Other servers find this account.", bundle: .module,
                        comment: "Move here check")
                    : String(
                        localized:
                            "Other servers may not find this account, and your followers could not follow it. Ask your administrator to look at the checks of Aloha Social.",
                        bundle: .module, comment: "Move here check")),
            MoveInCheck(
                id: .cron, isMet: readiness.cron,
                text: readiness.cron
                    ? String(
                        localized: "Background jobs run on this server.", bundle: .module,
                        comment: "Move here check")
                    : String(
                        localized:
                            "Background jobs do not run on this server, so nothing would be brought here and no follower answered. Ask your administrator to set up cron.",
                        bundle: .module, comment: "Move here check")),
        ]
    }

    static func all(_ readiness: MoveInReadiness) -> [MoveInCheck] {
        var checks = [
            MoveInCheck(
                id: .arrived, isMet: readiness.arrived == .done, text: arrived(readiness.arrived))
        ]
        checks += server(readiness)
        checks.append(
            MoveInCheck(
                id: .alias, isMet: readiness.alias,
                text: readiness.alias
                    ? String(
                        localized: "This account names the old one as yours.", bundle: .module,
                        comment: "Move here check")
                    : String(
                        localized:
                            "This account no longer names the old one, so your old server would refuse. Add it again as an alias below.",
                        bundle: .module, comment: "Move here check")))
        if readiness.approvesFollowers {
            checks.append(
                MoveInCheck(
                    id: .approvesFollowers, isMet: false,
                    text: String(
                        localized:
                            "You approve who follows you, so every follower who comes would wait for you. Turn that off until they are here.",
                        bundle: .module, comment: "Move here check")))
        }
        return checks
    }

    private static func arrived(_ arrived: MoveInReadiness.Arrived) -> String {
        switch arrived {
        case .done:
            String(
                localized: "Your follows and posts have arrived.", bundle: .module,
                comment: "Move here check")
        case .incomplete:
            String(
                localized:
                    "Not all of your follows and posts have arrived. You can move your followers all the same, and bring the rest later.",
                bundle: .module, comment: "Move here check")
        case .none, .running:
            String(
                localized: "Your follows and posts are still on their way.", bundle: .module,
                comment: "Move here check")
        }
    }
}
