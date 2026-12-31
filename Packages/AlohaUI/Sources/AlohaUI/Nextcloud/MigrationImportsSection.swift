// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// Where the queued imports have got to: each with its progress, and a
/// finished one dismissable. Polled while any of them is still running —
/// `GET /api/v1/migration/imports` is the list the server's own Migration page
/// polls too.
///
/// Shared by Migration and the Bluesky settings, which narrows it to the kind
/// it starts. `reload` is bumped by whoever just queued something.
struct MigrationImportsSection: View {
    @Environment(\.alohaPalette) private var palette

    let session: AccountSession
    /// Only these kinds, or every kind when `nil`.
    var kinds: Set<String>?
    var reload: Int = 0
    /// Told the list each time it is read.
    var onLoad: ([MigrationImport]) -> Void = { _ in }

    @State private var imports: [MigrationImport] = []
    @State private var errorMessage: String?
    @State private var dismissing: Set<String> = []
    @State private var isRepeating = false
    /// Bumped to read the list again after another run was queued from it.
    @State private var repeats = 0

    private static let pollInterval: Duration = .seconds(3)

    private var shown: [MigrationImport] {
        guard let kinds else { return imports }
        return imports.filter { kinds.contains($0.kind.rawValue) }
    }

    var body: some View {
        Group {
            if !shown.isEmpty || errorMessage != nil {
                Section {
                    if let errorMessage {
                        AlohaErrorStrip(message: errorMessage) {
                            Task { await poll() }
                        }
                    }
                    ForEach(shown) { job in
                        row(job)
                    }
                } header: {
                    Text("Imports", bundle: .module, comment: "Migration section")
                }
            }
        }
        .task(id: [reload, repeats]) { await poll() }
    }

    private func row(_ job: MigrationImport) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            HStack {
                Text(MigrationImportText.title(job.kind))
                    .font(AlohaType.name)
                Spacer()
                statusLabel(job)
            }
            if job.status.isActive {
                if let progress = job.progress {
                    ProgressView(value: progress)
                        .accessibilityValue(
                            Text(progress, format: .percent.precision(.fractionLength(0))))
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
            if job.status.isActive {
                Text(MigrationImportText.progress(job))
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.secondaryLabel)
            } else if job.total > 0 {
                Text(
                    "\(job.done) of \(job.total) done, \(job.skipped) skipped, \(job.failed) failed",
                    bundle: .module, comment: "Migration import progress counts"
                )
                .font(AlohaType.meta)
                .foregroundStyle(palette.secondaryLabel)
            }
            if !job.status.isActive {
                outcome(job)
            }
            if job.isWorthRepeating {
                Button {
                    Task { await moveInAgain(job) }
                } label: {
                    Text("Try again", bundle: .module, comment: "Migration import action")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(
                    isRepeating || imports.contains { $0.kind == .moveIn && $0.status.isActive })
            }
            if job.status == .queued {
                Button {
                    Task { await dismiss(job) }
                } label: {
                    Text("Stop", bundle: .module, comment: "Migration import action")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint(
                    Text(
                        "What was brought over already stays", bundle: .module,
                        comment: "Migration import stop hint"))
            }
        }
        .padding(.vertical, AlohaMetrics.space1)
        .swipeActions(edge: .trailing) {
            if !job.status.isActive {
                Button(role: .destructive) {
                    Task { await dismiss(job) }
                } label: {
                    Label {
                        Text("Clear", bundle: .module, comment: "Migration import action")
                    } icon: {
                        Image(systemName: "xmark")
                    }
                }
            }
        }
        // Every swipe has a button too (docs/12 §3).
        .contextMenu {
            if !job.status.isActive {
                Button(role: .destructive) {
                    Task { await dismiss(job) }
                } label: {
                    Label {
                        Text("Clear", bundle: .module, comment: "Migration import action")
                    } icon: {
                        Image(systemName: "xmark")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// What is missing of a finished import and why, so that it can be acted
    /// on.
    @ViewBuilder private func outcome(_ job: MigrationImport) -> some View {
        if job.status == .failed {
            Text(MigrationImportText.failure(job))
                .font(AlohaType.meta)
                .foregroundStyle(palette.destructive)
        }
        ForEach(MigrationImportText.missing(job), id: \.self) { line in
            Text(line)
                .font(AlohaType.meta)
        }
        ForEach(job.report.log.prefix(5), id: \.self) { line in
            Text(line)
                .font(AlohaType.meta)
                .foregroundStyle(palette.tertiaryLabel)
        }
        let named = job.report.failures.prefix(5)
        ForEach(named, id: \.self) { failure in
            Text(verbatim: "\(failure.what) — \(failure.why)")
                .font(AlohaType.meta)
                .foregroundStyle(palette.tertiaryLabel)
        }
        if !named.isEmpty, job.failed > named.count {
            Text(
                "and \(job.failed - named.count) more", bundle: .module,
                comment: "Migration import: failures beyond the ones named"
            )
            .font(AlohaType.meta)
            .foregroundStyle(palette.tertiaryLabel)
        }
    }

    private func statusLabel(_ job: MigrationImport) -> some View {
        Group {
            switch job.status {
            case .running where job.waiting != nil, .queued:
                Text("Waiting", bundle: .module, comment: "Migration import status")
            case .running: Text("Running", bundle: .module, comment: "Migration import status")
            case .done: Text("Done", bundle: .module, comment: "Migration import status")
            case .failed: Text("Failed", bundle: .module, comment: "Migration import status")
            case .unknown: Text(verbatim: "")
            }
        }
        .font(AlohaType.meta.weight(.semibold))
        .foregroundStyle(job.status == .failed ? palette.destructive : palette.secondaryLabel)
    }

    /// Reads the list, and again every few seconds while something on it is
    /// still running. Cancelled with the view, or when `reload` changes.
    private func poll() async {
        while !Task.isCancelled {
            do {
                imports = try await session.client.decode(
                    MigrationImportList.self, from: Endpoint.migration.imports
                ).imports
                onLoad(imports)
                errorMessage = nil
            } catch APIError.notFound {
                // A server without the queue: nothing to show.
                imports = []
                return
            } catch {
                guard !Task.isCancelled else { return }
                await session.handle(error)
                errorMessage = LoadFailure.message(for: error)
                return
            }
            guard shown.contains(where: { $0.status.isActive }) else { return }
            try? await Task.sleep(for: Self.pollInterval)
        }
    }

    private func dismiss(_ job: MigrationImport) async {
        guard dismissing.insert(job.id).inserted else { return }
        defer { dismissing.remove(job.id) }
        do {
            imports = try await session.client.decode(
                MigrationImportList.self, from: Endpoint.migration.dismissImport(job.id)
            ).imports
            onLoad(imports)
        } catch {
            await session.handle(error)
            errorMessage = LoadFailure.message(for: error)
        }
    }

    /// Moves in once more from the same account; only what is missing comes.
    private func moveInAgain(_ job: MigrationImport) async {
        guard !isRepeating else { return }
        isRepeating = true
        defer { isRepeating = false }
        do {
            _ = try await session.client.decode(
                MigrationQueued.self,
                from: Endpoint.migration.moveIn(
                    handle: job.options.acct, follows: job.options.follows,
                    posts: job.options.posts, fetchMedia: true))
            repeats += 1
        } catch {
            await session.handle(error)
            errorMessage = LoadFailure.message(for: error)
        }
    }
}

/// What a queued import is called on screen, and what is said about it.
enum MigrationImportText {
    /// How far an import that is not finished has got, and what it waits for.
    static func progress(_ job: MigrationImport) -> String {
        let counted =
            job.total > 0
            ? String(
                localized: "\(job.done) of \(job.total)", bundle: .module,
                comment: "Migration import: done out of all") : nil
        if let waiting = job.waiting {
            return [counted, self.waiting(waiting)].compactMap { $0 }.joined(separator: " · ")
        }
        switch job.step {
        case "reading-following":
            return String(
                localized: "Reading whom your old account follows: \(job.stepCount) so far",
                bundle: .module, comment: "Migration import step")
        case "reading-posts":
            return String(
                localized: "Reading the posts of your old account: \(job.stepCount) so far",
                bundle: .module, comment: "Migration import step")
        default:
            break
        }
        if let counted { return counted }
        return job.status == .queued
            ? String(
                localized: "It runs in the background and starts in a few minutes.",
                bundle: .module, comment: "Migration import step")
            : String(localized: "Starting…", bundle: .module, comment: "Migration import step")
    }

    private static func waiting(_ waiting: MigrationImport.Waiting) -> String {
        let time = waiting.until?.formatted(date: .omitted, time: .shortened)
        switch (waiting.reason, time) {
        case (.followLimit, _):
            return String(
                localized:
                    "This server follows only so many accounts an hour. It goes on by itself in a while.",
                bundle: .module, comment: "Migration import waiting")
        case (.unreachable, let time?):
            return String(
                localized: "Some servers did not answer. They are asked once more at \(time).",
                bundle: .module, comment: "Migration import waiting, with a time of day")
        case (.serverBusy, let time?):
            return String(
                localized:
                    "The other server asked for a pause or did not answer. It goes on by itself at \(time).",
                bundle: .module, comment: "Migration import waiting, with a time of day")
        default:
            return String(
                localized: "It goes on by itself in a while.", bundle: .module,
                comment: "Migration import waiting")
        }
    }

    /// Why an import stopped: the server's sentence, where it has one.
    static func failure(_ job: MigrationImport) -> String {
        if let error = job.report["error"], !error.isEmpty { return error }
        return String(
            localized:
                "The import stopped because of a problem on the server. Try again; if it happens again, ask your administrator.",
            bundle: .module, comment: "Migration import failed without a reason")
    }

    /// What did not arrive of a finished move here, and what to do about it.
    static func missing(_ job: MigrationImport) -> [String] {
        let report = job.report
        var missing: [String] = []
        if report["following_complete"] == "no" {
            let found = report.count("following_found")
            switch report["following_incomplete"] {
            case "hidden":
                missing.append(
                    String(
                        localized:
                            "Your old server hides whom you follow. Export the list there and import the file here.",
                        bundle: .module, comment: "Move here incomplete"))
            case "too-many":
                missing.append(
                    String(
                        localized: "Only the first \(found) accounts were taken over.",
                        bundle: .module, comment: "Move here incomplete, always thousands"))
            default:
                missing.append(
                    String(
                        localized:
                            "Your old server stopped answering: \(found) of the \(report.count("following_total")) accounts you follow were read.",
                        bundle: .module, comment: "Move here incomplete"))
            }
        }
        if report["posts_complete"] == "no" {
            let found = report.count("posts_found")
            switch report["posts_incomplete"] {
            case "hidden":
                missing.append(
                    String(
                        localized:
                            "Your old server does not show your posts. Export the archive there and import the file here.",
                        bundle: .module, comment: "Move here incomplete"))
            case "too-many":
                missing.append(
                    String(
                        localized: "Only your newest \(found) posts were read.",
                        bundle: .module, comment: "Move here incomplete, always thousands"))
            default:
                missing.append(
                    String(
                        localized:
                            "Your old server stopped answering. Posts read so far: \(found), the newest ones.",
                        bundle: .module, comment: "Move here incomplete"))
            }
        }
        return missing
    }

    static func title(_ kind: MigrationImport.Kind) -> String {
        switch kind {
        case .follows:
            String(localized: "People you follow", bundle: .module, comment: "Migration list")
        case .blocks:
            String(localized: "Blocked accounts", bundle: .module, comment: "Migration list")
        case .mutes: String(localized: "Muted accounts", bundle: .module, comment: "Migration list")
        case .lists: String(localized: "Your lists", bundle: .module, comment: "Migration list")
        case .posts:
            String(localized: "Posts from an archive", bundle: .module, comment: "Migration import")
        case .bookmarks: String(localized: "Bookmarks", bundle: .module, comment: "Migration list")
        case .domainBlocks:
            String(localized: "Blocked servers", bundle: .module, comment: "Migration list")
        case .moveIn:
            String(localized: "Moving here", bundle: .module, comment: "Migration import kind")
        case .blueskyFollows:
            String(
                localized: "Following who a Bluesky account follows",
                bundle: .module, comment: "Migration import kind")
        case .other(let raw): raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
