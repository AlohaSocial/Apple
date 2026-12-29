// SPDX-License-Identifier: MIT

import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import AlohaUI

// What a composer must never do: lose what somebody wrote, or post it twice.

@Suite("Editing a post keeps what the edit is not about")
@MainActor
struct ComposerEditTests {
    private func pollPost(
        endsIn seconds: TimeInterval = 3_600, expired: Bool = false, counts: Bool = false
    ) -> Status {
        var status = Status(id: "77", account: Account(id: "1", username: "alice", acct: "alice"))
        status.createdAt = Date().addingTimeInterval(-3 * 86_400)
        status.sensitive = true
        status.poll = Poll(
            id: "p1", expiresAt: Date().addingTimeInterval(seconds), expired: expired,
            multiple: true,
            options: ["Yes", "No"].map { .init(title: $0, votesCount: counts ? 3 : nil) })
        return status
    }

    private func edit(
        _ status: Status, text: String = "Lunch?", warning: String = ""
    ) async throws -> (ComposerModel, ComposerServer) {
        let (session, server) = try await makeSession()
        return (
            ComposerModel(
                session: session, editing: status, source: try source(text, warning: warning)),
            server
        )
    }

    @Test("The poll goes along unchanged, and the media stay covered")
    func keepsPollAndSensitive() async throws {
        let (model, server) = try await edit(pollPost())
        model.text = "Lunch today?"
        #expect(model.pollEditConsequences.isEmpty)
        _ = await model.post(skippingAltTextCheck: true)

        let sent = try #require(await server.first("PUT", "api/v1/statuses/77"))
        // Without the poll Mastodon deletes it with its votes; with other
        // choices, or another `multiple`, it deletes the votes.
        #expect(sent.values("poll[options][]") == ["Yes", "No"])
        #expect(sent.value("poll[multiple]") == "true")
        // The counts were left out of a running poll: hidden until it ends.
        #expect(sent.value("poll[hide_totals]") == "true")
        let left = try #require(sent.value("poll[expires_in]").flatMap { Int($0) })
        #expect((3_580...3_600).contains(left))
        #expect(sent.value("sensitive") == "true")
    }

    @Test("A poll whose counts show keeps showing them")
    func keepsVisibleTotals() async throws {
        let (model, _) = try await edit(pollPost(counts: true))
        #expect(!model.pollHideTotals)
    }

    @Test("Changing or removing the poll says what it does to the votes")
    func saysWhatHappensToVotes() async throws {
        let (model, _) = try await edit(pollPost())
        model.pollOptions[1] = "Never"
        #expect(model.pollEditConsequences == [.resetsVotes])
        model.pollOptions[1] = "No"
        #expect(model.pollEditConsequences.isEmpty)
        model.pollMultiple = false
        #expect(model.pollEditConsequences == [.resetsVotes])
        model.pollOptions = []
        #expect(model.pollEditConsequences == [.removesPoll])
    }

    @Test("A poll that has ended opens for the server's minimum, and says so")
    func endedPoll() async throws {
        let (model, server) = try await edit(
            pollPost(endsIn: -600, expired: true, counts: true))
        #expect(model.pollEditConsequences == [.reopens(300)])
        _ = await model.post(skippingAltTextCheck: true)
        let sent = try #require(await server.first("PUT", "api/v1/statuses/77"))
        #expect(sent.value("poll[expires_in]") == "300")
        #expect(sent.values("poll[options][]") == ["Yes", "No"])
    }

    @Test("The time left is what is asked for, within the server's bounds")
    func remainingDuration() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func left(_ seconds: TimeInterval) -> Int {
            PollRules.remainingDuration(
                of: Poll(id: "p", expiresAt: now.addingTimeInterval(seconds)),
                within: .mastodonDefaults, now: now)
        }
        #expect(left(4_000) == 4_000)
        #expect(left(4_000.2) == 4_001)
        #expect(left(20) == 300)
        #expect(left(-86_400) == 300)
        #expect(left(1e12) == Int(ServerLimits.mastodonDefaults.maxPollExpiration))
    }

    @Test("A redraft keeps the poll whole and the media covered")
    func redraftKeepsBoth() async throws {
        let (session, _) = try await makeSession()
        var status = pollPost()
        status.poll?.expiresAt = status.createdAt.addingTimeInterval(6 * 3_600)
        let model = ComposerModel(
            session: session, redrafting: status, source: try source("Lunch?"))
        #expect(model.pollOptions == ["Yes", "No"])
        #expect(model.pollMultiple)
        #expect(model.pollHideTotals)
        #expect(model.pollExpiresIn == 6 * 3_600)
        #expect(model.draftSnapshot.sensitive)
        // And as a draft reopened.
        let reopened = ComposerModel(session: session, draft: model.draftSnapshot)
        #expect(reopened.draftSnapshot.sensitive)
    }

    @Test("Taking the warning off an edited post says so to the server")
    func removesWarning() async throws {
        var status = Status(id: "77", account: Account(id: "1", username: "alice", acct: "alice"))
        status.sensitive = true
        let (model, server) = try await edit(status, warning: "politics")
        model.showsContentWarningField = false
        _ = await model.post(skippingAltTextCheck: true)
        let sent = try #require(await server.first("PUT", "api/v1/statuses/77"))
        #expect(sent.value("spoiler_text") == "")
        #expect(sent.value("sensitive") == "false")
    }

    @Test("Any change holds the sheet, not only one to the text")
    func everyChangeCounts() async throws {
        var status = pollPost()
        status.mediaAttachments = [MediaAttachment(id: "m1", type: .image)]
        func changed(_ change: (ComposerModel) async -> Void) async throws -> Bool {
            let (model, _) = try await edit(status)
            #expect(!model.hasEdits)
            await change(model)
            return model.hasEdits
        }
        #expect(try await changed { $0.visibility = .private })
        #expect(
            try await changed {
                $0.showsContentWarningField = true
                $0.spoilerText = "food"
            })
        #expect(try await changed { $0.removeAttachment("m1") })
        #expect(try await changed { await $0.saveDescription("A bay", for: "m1").value })
        #expect(try await changed { $0.keepsPollEnd = false })
        #expect(
            try await !changed {
                $0.text += "!"
                $0.text = "Lunch?"
            })

        let held = ComposerDismissal(
            text: "a", spoilerText: "", hasAttachments: false, hasPoll: false,
            threadSegments: [], editBaseline: "a", hasOtherEdits: true)
        #expect(held.isGuarded)
    }

    @Test("An edit that fails never waits for the send queue")
    func editsDoNotQueue() async throws {
        let (model, server) = try await edit(pollPost())
        await server.fail("PUT", "api/v1/statuses/77", with: offline)
        model.text = "Dinner?"
        #expect(await model.post(skippingAltTextCheck: true) == false)
        #expect(!model.isQueuedForSend)
    }
}

@Suite("A content warning counts while it is on show")
@MainActor
struct HiddenWarningTests {
    @Test("Closed, it is neither counted, saved nor sent; opened again, it is back")
    func hiddenWarning() async throws {
        let (session, server) = try await makeSession()
        let model = ComposerModel(session: session)
        model.text = "Hello"
        model.showsContentWarningField = true
        model.spoilerText = "politics"
        let counted = try #require(model.remainingCharacters)
        #expect(model.draftSnapshot.spoilerText == "politics")

        model.showsContentWarningField = false
        #expect(model.remainingCharacters == counted + "politics".count)
        #expect(model.draftSnapshot.spoilerText.isEmpty)
        #expect(!model.draftSnapshot.sensitive)
        model.showsContentWarningField = true
        #expect(model.activeSpoilerText == "politics")

        model.showsContentWarningField = false
        #expect(await model.post(skippingAltTextCheck: true))
        let sent = try #require(await server.posts.first)
        #expect(sent.value("spoiler_text") == nil)
        #expect(sent.value("sensitive") == "false")
    }

    @Test("A reply opens behind the warning of what it answers")
    func replyCarriesWarning() async throws {
        let (session, server) = try await makeSession()
        var status = Status(id: "90", account: Account(id: "2", username: "bob", acct: "bob"))
        status.spoilerText = "politics"
        let model = ComposerModel(session: session, replyTo: status)
        await model.prepare()
        #expect(model.showsContentWarningField)
        #expect(model.spoilerText == "politics")
        // Not the person's own words, so nothing a swipe would lose.
        #expect(model.ownSpoilerText.isEmpty)

        #expect(await model.post(skippingAltTextCheck: true))
        #expect(await server.posts.first?.value("spoiler_text") == "politics")
    }

    @Test("Moved to another account, a closed warning stays closed")
    func staysClosedWhenMoved() async throws {
        let (session, _) = try await makeSession()
        let (other, _) = try await makeSession()
        let model = ComposerModel(session: session)
        await model.prepare()
        model.text = "Hello"
        model.spoilerText = "politics"
        model.showsContentWarningField = false
        let moved = try await model.moved(to: other)
        #expect(moved.activeSpoilerText.isEmpty)
        #expect(moved.spoilerText == "politics")
    }
}

@Suite("Every post of a thread is one the server takes")
@MainActor
struct ThreadSegmentTests {
    @Test("Empty segments are left out, and the rest stay a chain")
    func blanksAreDropped() async throws {
        let (session, server) = try await makeSession()
        let model = ComposerModel(session: session)
        model.text = "one"
        model.threadSegments = ["", "two", " \n", "three", ""]
        #expect(await model.post(skippingAltTextCheck: true))
        #expect(await server.posts.map { $0.value("status") } == ["one", "two", "three"])

        // One an older version left on the queue with an empty segment.
        _ = try await session.supportStore.saveDraft(
            DraftSnapshot(
                accountID: session.id, text: "four", queuedForSend: true,
                threadSegments: ["", "five"]))
        #expect(await SendQueue.drain(session: session) == 1)
        #expect(
            await server.posts.map { $0.value("status") } == [
                "one", "two", "three", "four", "five",
            ])
    }

    @Test("Each is held to the server's limit, with a count of its own")
    func lengthIsChecked() async throws {
        let (session, _) = try await makeSession()
        let model = ComposerModel(session: session)
        let limit = model.limits.maxStatusCharacters
        model.text = "one"
        model.threadSegments = ["", "two"]
        #expect(model.remainingCharacters(inSegment: 0) == nil)
        #expect(model.remainingCharacters(inSegment: 1) == limit - 3)
        #expect(model.canPost)

        model.threadSegments[1] = String(repeating: "x", count: limit)
        #expect(model.canPost)
        // The warning goes out with every one of them.
        model.showsContentWarningField = true
        model.spoilerText = "cw"
        #expect(model.remainingCharacters(inSegment: 1) == -2)
        #expect(!model.canPost)
        #expect(model.remainingCharacters(inSegment: 7) == nil)
    }

    @Test("An account that marks its media sensitive does so in every post")
    func defaultSensitive() async throws {
        let (session, server) = try await makeSession()
        await session.updateSettings { $0.defaultSensitive = true }
        let model = ComposerModel(session: session)
        model.text = "one"
        model.threadSegments = ["two"]
        #expect(await model.post(skippingAltTextCheck: true))
        #expect(await server.posts.map { $0.value("sensitive") } == ["true", "true"])
    }
}

@Suite("A post waiting for the network")
@MainActor
struct WaitingPostTests {
    /// A composer whose post failed for want of a network.
    private func waiting(
        _ text: String = "From the tunnel"
    ) async throws -> (ComposerModel, AccountSession, ComposerServer) {
        let (session, server) = try await makeSession()
        await server.fail("POST", "api/v1/statuses", with: offline)
        let model = ComposerModel(session: session)
        model.text = text
        #expect(await model.post(skippingAltTextCheck: true) == false)
        #expect(model.isQueuedForSend)
        await server.stopFailing()
        return (model, session, server)
    }

    @Test("Closing keeps it waiting, unless the person says otherwise")
    func closing() async throws {
        let (model, session, _) = try await waiting()
        await model.saveDraftIfNeeded()
        #expect(try await session.supportStore.queuedDrafts(accountID: session.id).count == 1)

        model.keepAsDraft()
        await model.saveDraftIfNeeded()
        #expect(try await session.supportStore.queuedDrafts(accountID: session.id).isEmpty)
        #expect(
            try await session.supportStore.drafts(accountID: session.id).map(\.text)
                == ["From the tunnel"])
    }

    @Test("Any edit takes it off the queue, and the edit is what is kept")
    func editingLeavesQueue() async throws {
        let changes: [@MainActor @Sendable (ComposerModel) -> Void] = [
            { $0.text += ", half a th" }, { $0.visibility = .private },
            { $0.threadSegments = ["more"] }, { $0.pollOptions = ["Yes", "No"] },
        ]
        for change in changes {
            let (model, session, server) = try await waiting()
            change(model)
            #expect(!model.isQueuedForSend)
            await model.preserveDraft()
            #expect(await SendQueue.drain(session: session) == 0)
            #expect(await server.posts.count == 1)
            let kept = try await session.supportStore.drafts(accountID: session.id)
            #expect(kept.map(\.text) == [model.text])
            #expect(kept.map(\.visibility) == [model.visibility])
        }
    }

    @Test("The queue leaves a post alone while its composer is open")
    func skipsOpenComposers() async throws {
        let (model, session, server) = try await waiting()
        _ = try await session.supportStore.saveDraft(
            DraftSnapshot(accountID: session.id, text: "Another", queuedForSend: true))
        OpenComposers.note(model)
        #expect(await SendQueue.drain(session: session) == 1)
        #expect(await server.posts.map { $0.value("status") } == ["From the tunnel", "Another"])

        OpenComposers.forget(model)
        #expect(await SendQueue.drain(session: session) == 1)
        #expect(await server.posts.last?.value("status") == "From the tunnel")
    }

    @Test("Edited after the queue sent it, the new words are kept and nothing goes out unasked")
    func earlierVersionSent() async throws {
        let (model, session, server) = try await waiting()
        // The app, while the composer is open in the share sheet.
        #expect(await SendQueue.drain(session: session) == 1)
        model.text = "From the tunnel, with more to say"

        #expect(await model.post(skippingAltTextCheck: true) == false)
        #expect(model.errorMessage != nil)
        #expect(await server.posts.count == 2)
        #expect(
            try await session.supportStore.drafts(accountID: session.id).map(\.text)
                == ["From the tunnel, with more to say"])

        // Asked again, it is a post of its own, with its own key.
        #expect(await model.post(skippingAltTextCheck: true))
        let posts = await server.posts
        #expect(posts.count == 3)
        #expect(posts[2].idempotencyKey != posts[1].idempotencyKey)
        #expect(try await session.supportStore.drafts(accountID: session.id).isEmpty)
    }

    @Test("Closed while it is on its way, the queue does not send it as well")
    func oneSender() async throws {
        let (model, session, server) = try await waiting()
        await server.hold("POST", "api/v1/statuses")
        let posting = Task { await model.post(skippingAltTextCheck: true) }
        await server.waitForHeld()

        // Beside it, so that a queue that did send would show rather than
        // wait here for the server.
        let draining = Task { await SendQueue.drain(session: session) }
        for _ in 0..<50 { await Task.yield() }
        await server.release()
        #expect(await draining.value == 0)
        #expect(await posting.value)
        #expect(await server.posts.count == 2)
        #expect(try await session.supportStore.drafts(accountID: session.id).isEmpty)
    }

    @Test("Taken off the queue while another goes out, a post stays where it is")
    func rereadsBeforeSending() async throws {
        let (session, server) = try await makeSession()
        _ = try await session.supportStore.saveDraft(
            DraftSnapshot(accountID: session.id, text: "first", queuedForSend: true))
        var second = DraftSnapshot(
            accountID: session.id, text: "second", queuedForSend: true, threadIndex: 1)
        _ = try await session.supportStore.saveDraft(second)
        await server.hold("POST", "api/v1/statuses")
        let draining = Task { await SendQueue.drain(session: session) }
        await server.waitForHeld()
        second.queuedForSend = false
        _ = try await session.supportStore.saveDraft(second)
        await server.release()

        #expect(await draining.value == 1)
        #expect(await server.posts.map { $0.value("status") } == ["first"])
    }

    @Test("A draft opened from the queue and closed untouched goes back to it")
    func reopenedUntouched() async throws {
        let (session, _) = try await makeSession()
        let draft = DraftSnapshot(accountID: session.id, text: "Later", queuedForSend: true)
        let untouched = ComposerModel(session: session, draft: draft)
        #expect(untouched.isQueuedForSend)
        await untouched.saveDraftIfNeeded()
        #expect(try await session.supportStore.queuedDrafts(accountID: session.id).count == 1)

        let edited = ComposerModel(session: session, draft: draft)
        edited.text = "Later, perh"
        await edited.saveDraftIfNeeded()
        #expect(try await session.supportStore.queuedDrafts(accountID: session.id).isEmpty)
    }

    @Test("A redraft does not wait: the queue would leave the original up beside it")
    func redraftsDoNotQueue() async throws {
        let (session, server) = try await makeSession()
        await server.fail("POST", "api/v1/statuses", with: offline)
        let status = Status(id: "77", account: Account(id: "1", username: "alice", acct: "alice"))
        let model = ComposerModel(
            session: session, redrafting: status, source: try source("Again"))
        #expect(await model.post(skippingAltTextCheck: true) == false)
        #expect(!model.isQueuedForSend)
        #expect(try await session.supportStore.queuedDrafts(accountID: session.id).isEmpty)
        #expect(try await session.supportStore.drafts(accountID: session.id).count == 1)
    }

    @Test("A request that was cancelled is not a refusal, and no network is not waited for")
    func cancelledIsLater() async throws {
        let (session, server) = try await makeSession()
        await server.fail("POST", "api/v1/statuses", with: .cancelled)
        for text in ["one", "two"] {
            _ = try await session.supportStore.saveDraft(
                DraftSnapshot(accountID: session.id, text: text, queuedForSend: true))
        }
        #expect(await SendQueue.drain(session: session) == 0)
        let queued = try await session.supportStore.queuedDrafts(accountID: session.id)
        #expect(queued.count == 2)
        #expect(queued.allSatisfy { $0.lastSendError == nil })
        #expect(await server.posts.map(\.failsFast) == [true])
    }

    @Test("A pass that was cancelled sends nothing more")
    func cancelledPassStops() async throws {
        let (session, server) = try await makeSession()
        for (index, text) in ["one", "two"].enumerated() {
            _ = try await session.supportStore.saveDraft(
                DraftSnapshot(
                    accountID: session.id, text: text, queuedForSend: true, threadIndex: index))
        }
        await server.hold("POST", "api/v1/statuses")
        let draining = Task { await SendQueue.drain(session: session) }
        await server.waitForHeld()
        draining.cancel()
        await server.release()
        #expect(await draining.value == 1)
        #expect(await server.posts.count == 1)
        #expect(
            try await session.supportStore.queuedDrafts(accountID: session.id).map(\.text)
                == ["two"])
    }
}

@Suite("A composer that is done with leaves nothing behind")
@MainActor
struct FinishedComposerTests {
    @Test("A save under way when the post moves to another account does not come back")
    func saveInFlight() async throws {
        let (session, _) = try await makeSession()
        for _ in 0..<20 {
            let model = ComposerModel(session: session)
            model.text = "Moving house"
            let saving = Task { await model.saveDraftIfNeeded() }
            await Task.yield()
            await model.abandonAfterMove()
            await saving.value
        }
        #expect(try await session.supportStore.drafts(accountID: session.id).isEmpty)
    }

    @Test("A post that went out cannot move, nor go out again")
    func postedStays() async throws {
        let (session, server) = try await makeSession()
        let model = ComposerModel(session: session)
        model.text = "Out"
        #expect(model.accountSwitchBlock() == nil)
        #expect(await model.post(skippingAltTextCheck: true))
        #expect(model.accountSwitchBlock() == .busy)
        #expect(await model.post(skippingAltTextCheck: true))
        #expect(await server.posts.count == 1)
    }

    @Test("Sending files again is one stretch: nothing posts between two of them")
    func noPostBetweenFiles() async throws {
        let (session, _) = try await makeSession()
        let model = ComposerModel(session: session)
        model.text = "Two pictures"
        let jpeg = try picture()
        await model.uploader.whileFetching {
            for name in ["a.jpg", "b.jpg"] {
                await model.uploader.add(data: jpeg, filename: name, mimeType: "image/jpeg")
                #expect(!model.canPost)
            }
        }
        #expect(model.canPost)
        #expect(model.attachments.count == 2)
    }
}

@Suite("Attachments move while the server answers")
@MainActor
struct AttachmentRaceTests {
    private func uploaded(
        _ count: Int
    ) async throws -> (ComposerUploader, AccountSession, ComposerServer) {
        let (session, server) = try await makeSession()
        let uploader = ComposerUploader(session: session)
        let jpeg = try picture()
        for index in 0..<count {
            await uploader.add(data: jpeg, filename: "\(index).jpg", mimeType: "image/jpeg")
        }
        #expect(uploader.attachments.map(\.id) == (0..<count).map { "media-\($0 + 1)" })
        return (uploader, session, server)
    }

    @Test("A description lands on its picture though one before it was removed")
    func descriptionFollowsPicture() async throws {
        let (uploader, _, server) = try await uploaded(3)
        await server.hold("PUT", "api/v1/media/media-2")
        let describing = Task { await uploader.updateDescription("A bay", for: "media-2") }
        await server.waitForHeld()
        uploader.remove("media-1")
        await server.release()
        await describing.value
        #expect(uploader.attachments.map(\.id) == ["media-2", "media-3"])
        #expect(uploader.attachments.map(\.description) == ["A bay", nil])
    }

    @Test("A picture removed while it is described stays removed")
    func removedStaysRemoved() async throws {
        for failure in [nil, offline] {
            let (uploader, _, server) = try await uploaded(1)
            if let failure { await server.fail("PUT", "api/v1/media/media-1", with: failure) }
            await server.hold("PUT", "api/v1/media/media-1")
            let describing = Task { await uploader.updateDescription("A bay", for: "media-1") }
            await server.waitForHeld()
            uploader.remove("media-1")
            await server.release()
            await describing.value
            #expect(uploader.attachments.isEmpty)
        }
    }

    #if canImport(CoreImage)
        @Test("A filter's picture takes the place of its own, with the newest description")
        func filterFollowsPicture() async throws {
            let (uploader, _, server) = try await uploaded(3)
            await server.hold("POST", "api/v2/media")
            let filtering = Task { await uploader.applyFilter(.mono, to: "media-2") }
            await server.waitForHeld()
            uploader.remove("media-1")
            await uploader.updateDescription("A bay", for: "media-2")
            await server.release()
            await filtering.value
            #expect(uploader.attachments.map(\.id) == ["media-4", "media-3"])
            #expect(uploader.attachments.first?.description == "A bay")
            #expect(uploader.filter(for: "media-4") == .mono)

            // A description still being written for the old one is not lost.
            await uploader.updateDescription("A grey bay", for: "media-2")
            #expect(uploader.attachments.first?.description == "A grey bay")
        }

        @Test("Removed while its filter goes up, a picture does not come back")
        func removedWhileFiltering() async throws {
            let (uploader, _, server) = try await uploaded(2)
            await server.hold("POST", "api/v2/media")
            let filtering = Task { await uploader.applyFilter(.mono, to: "media-2") }
            await server.waitForHeld()
            uploader.remove("media-2")
            await server.release()
            await filtering.value
            #expect(uploader.attachments.map(\.id) == ["media-1"])
        }

        @Test("Going back to the original follows its picture too")
        func originalFollowsPicture() async throws {
            let (uploader, _, server) = try await uploaded(2)
            await uploader.applyFilter(.mono, to: "media-2")
            #expect(uploader.attachments.map(\.id) == ["media-1", "media-3"])
            await server.hold("POST", "api/v2/media")
            let filtering = Task { await uploader.applyFilter(.none, to: "media-3") }
            await server.waitForHeld()
            uploader.remove("media-1")
            await server.release()
            await filtering.value
            #expect(uploader.attachments.map(\.id) == ["media-4"])
            #expect(uploader.filter(for: "media-4") == .none)
        }
    #endif

    @Test("A picture added while a draft's own are looked up is kept, after them")
    func restoreMerges() async throws {
        let (session, server) = try await makeSession()
        let model = ComposerModel(
            session: session,
            draft: DraftSnapshot(accountID: session.id, text: "Hi", uploadedMediaIDs: ["m1", "m2"]))
        await server.hold("GET", "api/v1/media/m1")
        let preparing = Task { await model.prepare() }
        await server.waitForHeld()
        await model.uploader.add(
            data: try picture(), filename: "new.jpg", mimeType: "image/jpeg")
        #expect(Set(model.draftSnapshot.uploadedMediaIDs) == ["m1", "m2", "media-1"])
        await server.release()
        await preparing.value
        #expect(model.attachments.map(\.id) == ["m1", "m2", "media-1"])
        OpenComposers.forget(model)
    }
}

@Suite("Trying a message again")
struct RetryKeyTests {
    @Test("The same words keep their key until they are out; other words get another")
    func keys() {
        var retry = RetryKey()
        let first = retry.key(for: "On my way")
        #expect(retry.key(for: "On my way") == first)
        let other = retry.key(for: "On my way!")
        #expect(other != first)
        retry.forget()
        #expect(retry.key(for: "On my way!") != other)
    }

    @Test("A finished send forgets its own key, not a newer send's")
    func forgetOnlyMatchingKey() {
        var retry = RetryKey()
        let first = retry.key(for: "First")
        let second = retry.key(for: "Second")
        #expect(first != second)
        retry.forget(first)
        #expect(retry.key(for: "Second") == second)
        retry.forget(second)
        #expect(retry.key(for: "Second") != second)
    }
}

// MARK: - Support

private let offline = APIError.transport(URLError(.notConnectedToInternet))

private func source(_ text: String, warning: String = "") throws -> StatusSource {
    try AlohaJSON.decoder.decode(
        StatusSource.self,
        from: JSONEncoder().encode(["id": "77", "text": text, "spoiler_text": warning]))
}

private func picture() throws -> Data {
    let context = try #require(
        CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
        CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

@MainActor
private func makeSession() async throws -> (AccountSession, ComposerServer) {
    let server = ComposerServer(MockAPIServer(configuration: .mastodon43, statusCount: 3))
    let container = StoreContainer.make(inMemory: true)
    let accounts = AccountStore(modelContainer: container)
    let base = try #require(URL(string: "https://cloud.example.test/"))
    let snapshot = try await accounts.addAccount(
        instanceHost: "cloud.example.test", apiBase: base,
        account: Account(id: "1", username: "alice", acct: "alice"),
        capabilities: .minimal(apiBase: base))
    let session = AccountSession(
        snapshot: snapshot, token: "test-token", transport: server,
        timelines: TimelineStore(modelContainer: container),
        support: SupportStore(modelContainer: container), accounts: accounts)
    return (session, server)
}

/// The mock server with its requests written down, any one of which can be
/// made to fail or held back while the composer goes on without it.
private actor ComposerServer: HTTPTransport {
    struct Request: Sendable {
        var route: String
        var fields: [URLQueryItem]
        var idempotencyKey: String?
        var failsFast: Bool

        func values(_ name: String) -> [String] {
            fields.filter { $0.name == name }.compactMap(\.value)
        }
        func value(_ name: String) -> String? { values(name).first }
    }

    private let server: MockAPIServer
    private(set) var requests: [Request] = []
    private var failures: [String: APIError] = [:]
    private var heldRoute: String?
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var uploads = 0

    init(_ server: MockAPIServer) { self.server = server }

    var posts: [Request] { requests.filter { $0.route == "POST api/v1/statuses" } }

    func first(_ method: String, _ path: String) -> Request? {
        requests.first { $0.route == "\(method) \(path)" }
    }

    func fail(_ method: String, _ path: String, with error: APIError) {
        failures["\(method) \(path)"] = error
    }

    func stopFailing() { failures = [:] }

    func hold(_ method: String, _ path: String) { heldRoute = "\(method) \(path)" }

    /// Returns once a held request has arrived.
    func waitForHeld() async {
        guard held.isEmpty else { return }
        await withCheckedContinuation { arrivals.append($0) }
    }

    func release() {
        heldRoute = nil
        for request in held { request.resume() }
        held = []
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await answer(request, failsFast: false)
    }

    func sendFailingFast(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await answer(request, failsFast: true)
    }

    private func answer(
        _ request: URLRequest, failsFast: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path().trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let route = "\(request.httpMethod ?? "GET") \(path)"
        requests.append(
            Request(
                route: route, fields: Self.fields(request.httpBody),
                idempotencyKey: request.value(forHTTPHeaderField: "Idempotency-Key"),
                failsFast: failsFast))
        if route == heldRoute {
            await withCheckedContinuation { continuation in
                held.append(continuation)
                for arrival in arrivals { arrival.resume() }
                arrivals = []
            }
        }
        if let failure = failures[route] { throw failure }

        // The mock server knows no uploads; each becomes a finished picture.
        if route == "POST api/v2/media" {
            uploads += 1
            return try media("media-\(uploads)", url: request.url)
        }
        if route.hasPrefix("GET api/v1/media/") {
            return try media(String(path.split(separator: "/").last ?? ""), url: request.url)
        }
        return try await server.send(request)
    }

    private func media(_ id: String, url: URL?) throws -> (Data, HTTPURLResponse) {
        let body = #"""
            {"id":"\#(id)","type":"image","url":"https://cloud.example.test/m.jpg",
            "preview_url":"https://cloud.example.test/m.jpg","remote_url":null,
            "description":null,"blurhash":null,"meta":{}}
            """#
        let response = try #require(
            url.flatMap {
                HTTPURLResponse(url: $0, statusCode: 200, httpVersion: nil, headerFields: nil)
            })
        return (Data(body.utf8), response)
    }

    private static func fields(_ body: Data?) -> [URLQueryItem] {
        guard let body, let string = String(data: body, encoding: .utf8) else { return [] }
        var components = URLComponents()
        guard !string.contains("\r\n") else { return [] }
        components.percentEncodedQuery = string.replacingOccurrences(of: "+", with: "%20")
        return components.queryItems ?? []
    }
}
