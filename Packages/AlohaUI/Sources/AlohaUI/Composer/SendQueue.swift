// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Network
import OSLog
import Observation

/// Posts what was written while the server could not be reached.
///
/// A post that fails for a reason that says nothing about the post — no
/// network, a timeout, a 5xx — is saved as a draft with `queuedForSend`, and
/// the composer says "Will post when you're online". This is what keeps that
/// promise (docs/07 §7): it drains on the way back to the foreground, when the
/// network returns, and in a background refresh. In order, one at a time, with
/// the key the draft was saved with, so a first attempt that did land is
/// recognised by the server rather than posted twice.
@MainActor
@Observable
public final class SendQueue {
    /// How many posts went out on the last pass, for anything that wants to
    /// say so.
    public private(set) var lastSentCount = 0

    private var isDraining = false
    /// Asked to drain while already at it: a post queued meanwhile was not
    /// on the list being worked through.
    private var isDrainRequested = false
    private weak var environment: AppEnvironment?
    @ObservationIgnored private var monitor: NWPathMonitor?
    private let logger = Logger(subsystem: "social.aloha.app", category: "send-queue")

    public init() {}

    /// Starts listening for the network to come back. Idempotent.
    public func attach(to environment: AppEnvironment) {
        self.environment = environment
        guard monitor == nil else { return }

        let monitor = NWPathMonitor()
        // The first update reports the current path, which is itself a fine
        // moment to drain: the app has just started.
        //
        // `@Sendable` by hand, for the reason `NextVideoPreloader` gives: the
        // monitor calls this on its own queue, and a handler inferred
        // main-actor-isolated traps there.
        monitor.pathUpdateHandler = { @Sendable [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in await self?.drainAll() }
        }
        monitor.start(queue: DispatchQueue(label: "social.aloha.app.send-queue"))
        self.monitor = monitor
    }

    /// Drains every signed-in account's queue.
    public func drainAll() async {
        guard let environment else { return }
        guard !isDraining else {
            isDrainRequested = true
            return
        }
        isDraining = true
        defer { isDraining = false }

        var sent = 0
        repeat {
            isDrainRequested = false
            for session in environment.sessions where !session.needsReauthentication {
                guard !Task.isCancelled else { break }
                sent += await Self.drain(session: session)
            }
        } while isDrainRequested && !Task.isCancelled
        lastSentCount = sent
        if sent > 0 {
            logger.info("sent \(sent, privacy: .public) queued posts")
            // Once for the pass, not once per post: a queue of five going
            // out when the train leaves the tunnel is one moment.
            Senses.shared.feel(.post)
        }
    }

    /// One account's queue. Returns how many posts went out.
    ///
    /// Stops at the first failure that could pass: the next post must not
    /// overtake one still waiting, or a thread comes out of order. A refusal
    /// takes that one post off the queue with the server's reason, because
    /// what was refused once will be refused again — it waits in Drafts.
    ///
    /// Each draft is read again just before it goes: the list may be minutes
    /// old by then, and the draft opened, edited or taken off the queue
    /// since. One that is open in a composer is passed over — it is still
    /// being written, and the composer sees to it when it closes.
    @discardableResult
    static func drain(session: AccountSession) async -> Int {
        guard let queued = try? await session.supportStore.queuedDrafts(accountID: session.id)
        else { return 0 }

        var sent = 0
        for listed in queued {
            guard !Task.isCancelled else { return sent }
            guard let draft = try? await session.supportStore.draft(id: listed.id),
                draft.queuedForSend, !OpenComposers.holds(draft.id), claim(draft.id)
            else { continue }
            defer { release(draft.id) }
            switch await send(draft, session: session) {
            case .sent:
                sent += 1
            case .refused(let message):
                try? await session.supportStore.markSendFailed(id: draft.id, message: message)
            case .later:
                return sent
            }
        }
        return sent
    }

    // MARK: - One sender at a time

    /// Drafts on their way out, or being opened, just now. A post has one
    /// sender at a time: the queue does not send what a composer is posting
    /// — closed meanwhile, say — and Drafts does not open what the queue is
    /// sending.
    private static var claimed: Set<UUID> = []

    /// Whether the draft is now the caller's, to `release` when done.
    static func claim(_ draftID: UUID) -> Bool { claimed.insert(draftID).inserted }

    static func release(_ draftID: UUID) { claimed.remove(draftID) }

    /// Shown where a draft cannot be opened or posted for being sent.
    nonisolated static var isBeingSent: String {
        String(
            localized: "This post is being sent right now.", bundle: .module,
            comment: "A draft can't be opened or posted: the send queue is sending it")
    }

    enum Outcome: Equatable {
        case sent
        case refused(String)
        case later
    }

    /// Sends one draft and the rest of its thread.
    ///
    /// Every post goes out with the key of its place in the thread, so a
    /// segment whose earlier attempt landed unseen is recognised rather than
    /// repeated. Whatever stops the thread part-way — a dropped connection or
    /// a refusal — leaves the draft as what is left of it: the next segment,
    /// replying to the last post that made it. The first post is never sent
    /// twice.
    static func send(_ draft: DraftSnapshot, session: AccountSession) async -> Outcome {
        // Refused before anything goes out, where the composer refuses it too:
        // scheduling the first post would leave the rest nothing to reply to.
        if draft.scheduledAt != nil, !draft.threadSegments.isEmpty {
            return .refused(ComposerModel.threadCannotBeScheduled)
        }

        var current = draft
        // An empty segment is refused by every server, and would leave the
        // ones after it behind.
        current.threadSegments.removeAll(where: ComposerModel.isBlank)
        let total = current.threadTotal
        var posted = 0
        do {
            while true {
                // Offline it fails at once: waiting two minutes for a network
                // would hold up every other account's queue, and a background
                // refresh has seconds. The path update brings it back.
                let response = try await session.client.send(
                    Endpoint.composing.post(
                        try await current.statusPost(session: session, total: total)
                    ).failingFast())
                let status: Status
                switch try PostResponse(decoding: response.data, scheduledAt: current.scheduledAt)
                {
                case .scheduled:
                    // The server has it and will post it at its time: sent, as
                    // far as the queue is concerned. Reading this as a failure
                    // would schedule it again on every pass.
                    try? await session.supportStore.deleteDraft(id: draft.id)
                    return .sent
                case .posted(let made):
                    status = made
                }
                session.notePosted(status)
                try? await session.timelineStore.updateStatus(
                    accountID: session.id, status: status)
                posted += 1
                guard !current.threadSegments.isEmpty else { break }
                current = current.resuming(
                    afterPosted: current.threadPosition + 1, lastPostedID: status.id)
            }
            try? await session.supportStore.deleteDraft(id: draft.id)
            return .sent
        } catch {
            // Part of the thread is out: keep only what is left, still queued
            // and under the same draft, so the outcome below — later or
            // refused — applies to that.
            if posted > 0 {
                current.queuedForSend = true
                _ = try? await session.supportStore.saveDraft(current)
            }
            return await outcome(of: error, sending: current, session: session)
        }
    }

    /// What a failure means for the queue: wait, or give this one up.
    private static func outcome(
        of error: any Error, sending draft: DraftSnapshot, session: AccountSession
    ) async -> Outcome {
        guard let error = error as? APIError else { return .later }
        if error.isTransient { return .later }
        // Stopped, by the system ending a background refresh, not refused.
        if case .cancelled = error { return .later }
        // A 401 pauses this account's queue and raises the sign-in banner;
        // nothing is discarded (docs/07 §7).
        await session.handle(error)
        if error.requiresReauthentication { return .later }
        if case .notFound = error, !draft.uploadedMediaIDs.isEmpty {
            return .refused(
                String(
                    localized:
                        "Its attachments expired on your server before it could be sent. Open it to add them again.",
                    bundle: .module, comment: "Queued post refused because its uploads are gone"))
        }
        return .refused(
            error.errorDescription
                ?? String(localized: "Couldn't post that.", bundle: .module, comment: "Post failed")
        )
    }
}

extension DraftSnapshot {
    /// How many posts the whole thread has, counting those already out.
    var threadTotal: Int { threadPosition + 1 + threadSegments.count }

    /// The post a queued draft sends, exactly as the composer would have: the
    /// games played, the AI label and the card added, the team, the place and
    /// the video's details carried, numbered where the account numbers its
    /// threads, and keyed by its place in the thread.
    @MainActor
    func statusPost(session: AccountSession, total: Int) async throws -> StatusPost {
        let isNextcloud = session.capabilities.isNextcloudSocial
        var body = ComposerCommands.resolve(text).text
        if threadPosition > 0, total > 1, session.settings.appendThreadNumbering {
            body = ComposerModel.numbered(body, position: threadPosition, total: total)
        }
        if isNextcloud, marksAsAIGenerated {
            body = ComposerModel.labelledAsAIGenerated(body)
        }
        var mediaIDs = uploadedMediaIDs
        if let cardBackgroundID,
            let card = try await ComposerModel.uploadCard(
                text: text, backgroundID: cardBackgroundID, session: session)
        {
            mediaIDs = [card]
        }
        var post = StatusPost(
            text: body, visibility: visibility,
            spoilerText: spoilerText.isEmpty ? nil : spoilerText,
            sensitive: sensitive, language: language, inReplyToID: inReplyToID,
            mediaIDs: mediaIDs, pollOptions: pollOptions, pollExpiresIn: pollExpiresIn,
            pollMultiple: pollMultiple, scheduledAt: scheduledAt,
            idempotencyKey: idempotencyKey(forPosition: threadPosition, text: text),
            quotedID: quotedID, quotePolicy: quotePolicy,
            placeID: placeID, placeName: placeID == nil ? placeName : nil,
            placeCountry: placeID == nil ? placeCountry : nil,
            postAs: postAs, videoTitle: videoTitle, videoCategory: videoCategory,
            videoLicence: videoLicence)
        post.pollHideTotals = pollHideTotals
        if isNextcloud { post.replyPolicy = replyPolicy.flatMap(ReplyPolicy.init(rawValue:)) }
        return post
    }
}
