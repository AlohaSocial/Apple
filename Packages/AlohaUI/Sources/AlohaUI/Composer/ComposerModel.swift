// SPDX-License-Identifier: MIT

import AlohaHTML
import AlohaIntelligence
import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import CoreGraphics
import Foundation
import Observation

@MainActor
@Observable
public final class ComposerModel {
    public var text = "" {
        didSet {
            // The key is regenerated only when content changes, which is what
            // makes retry-on-timeout safe without blocking a genuine re-edit.
            if text != oldValue { idempotencyKey = UUID().uuidString }
            updateCompletions()
        }
    }
    /// The content warning as typed. It counts, and goes out, only while its
    /// field is on show (`activeSpoilerText`).
    public var spoilerText = ""
    public var visibility: Visibility = .public
    public var showsContentWarningField = false
    public var pollOptions: [String] = []
    public var pollMultiple = false
    /// How long the poll runs, in seconds; one of `pollDurations`.
    public var pollExpiresIn = PollRules.defaultDuration
    /// Whether the counts stay hidden until the poll ends.
    public var pollHideTotals = false
    /// An edit leaves the poll ending when it does now, until the person
    /// chooses another duration.
    public var keepsPollEnd = false
    public var scheduledAt: Date?
    public var isShowingAltTextFor: MediaAttachment?
    public private(set) var completions: [String] = []
    /// Where the cursor is, as a character offset, which is what decides the
    /// word that suggestions are for; nil for the end of the text.
    public var cursorOffset: Int? {
        didSet { if cursorOffset != oldValue { updateCompletions() } }
    }
    public var isShowingMediaPicker = false
    public var isShowingAltTextWarning = false
    /// Whether the missing-description reminder has already been shown for
    /// this post. It nudges once: a second Post after "Let me add it" goes
    /// out as it is, because a reminder that comes back is a gate, and
    /// docs/07 §4 says this warns and never blocks.
    public private(set) var hasNudgedAboutAltText = false
    public var editingAltTextFor: String?
    public private(set) var isPosting = false
    public private(set) var errorMessage: String?

    // MARK: Nextcloud Social extras

    /// The post being quoted, when the composer opened for a quote. A
    /// reopened draft only knows the id, and fetches the post to show it.
    public private(set) var quoting: Status?
    /// Who may quote the new post: `public`, `followers` or `nobody`.
    public var quotePolicy: QuotePolicy = .public
    /// Who may reply to the new post (Aloha Social's `reply_policy`).
    public var replyPolicy: ReplyPolicy = .everyone
    /// Says the post was made with AI. There is no API field for it: the
    /// server reads it from a hashtag (`AiContentService::DEFAULT_TAGS`), so
    /// the switch adds one, which every other server can read too.
    public var marksAsAIGenerated = false
    /// The place this post is tagged with, if any.
    public var place: ComposerPlace?
    /// The language this post is written in. Defaults to the account's.
    public var language: String?
    /// Team accounts the viewer may post as, and the one chosen.
    public private(set) var teams: [TeamAccount] = []
    public var postAs: TeamAccount?
    /// PeerTube-style metadata, shown when a video is attached.
    public var videoTitle = ""
    public var videoCategory = ""
    public var videoLicence = ""
    /// Set after posting when a moderator must look at the post first.
    public private(set) var wasHeldForReview = false
    /// Set after posting when the server took the post for later rather than
    /// making it now: the time it says the post will go out, which the
    /// composer confirms instead of closing as though it had posted.
    public private(set) var scheduledFor: Date?
    /// The last attempt failed in a way that says nothing about whether the
    /// server made the post — a timeout, a dropped connection, a 5xx. The
    /// server only stores the `Idempotency-Key` once the post exists
    /// (`StatusApiController::createPost`), so a retry that overtakes a slow
    /// first attempt is not caught there. Checked before the next send.
    private var previousAttemptMayHaveLanded = false
    /// What `/dice`, `/flip` and `/pick` landed on, filled in as the post goes
    /// out. Shown once and then forgotten: the result is part of the post, not
    /// of the composer.
    public private(set) var playedGames: [ComposerCommands.Result] = []

    /// Which games this post has to play, for the hint under the box.
    public var pendingGames: [ComposerCommands.Result.Kind] {
        ComposerCommands.commands(in: text)
    }

    /// When set, a short post goes out drawn big on this background — the
    /// words as a picture, and the same words as the post and as the picture's
    /// description, so nothing is lost on a server that only sees the text.
    public var cardBackgroundID: String?
    /// Attachments that came from the server's GIF library rather than an
    /// upload; they never went through the uploader.
    public private(set) var libraryAttachments: [MediaAttachment] = []
    /// Library pictures asked for and not yet back.
    private var libraryAttachmentsInFlight = 0

    /// Whether an attachment is still on its way — an upload, a video the
    /// server is processing, a library picture. Posting now would leave it
    /// behind. A reopened draft still looking its uploads up does not count:
    /// those go out by id, and offline the lookups can take minutes to fail.
    public var isUploading: Bool {
        uploader.isBusy || libraryAttachmentsInFlight > 0
    }
    /// Focal points set here, by attachment id, so the strip can show a mark.
    public private(set) var focalPoints: [String: CGPoint] = [:]

    // MARK: - Describing every image at once

    /// Descriptions this device wrote that the person has not yet looked at,
    /// by attachment id.
    ///
    /// Suggestions, not descriptions: the text comes from what Vision
    /// recognised in the picture, phrased by a language model that is told it
    /// cannot see the photograph (`ImageDescription`). It can be plausible
    /// and wrong, and alt text is read *as* the picture by someone who cannot
    /// check it. So nothing here is sent to the server until the person
    /// accepts it in the editor, and an image holding only a suggestion still
    /// counts as undescribed — the reminder before posting still fires
    /// (docs/10 §4).
    public private(set) var altTextSuggestions: [String: String] = [:]

    /// How many images still need a description generated: no description
    /// and no suggestion waiting. Four pictures is the common case, and
    /// asking for each one separately is four round trips through the same
    /// sheet (docs/10 §4).
    public var imagesAwaitingDescription: Int {
        uploader.attachments.filter {
            $0.type == .image && !$0.hasAltText && altTextSuggestions[$0.id] == nil
        }.count
    }

    /// The images whose suggestion is waiting to be accepted, edited or
    /// discarded, in strip order.
    public var attachmentsAwaitingReview: [MediaAttachment] {
        attachments.filter { !$0.hasAltText && altTextSuggestions[$0.id] != nil }
    }

    public private(set) var isDescribingAll = false
    /// How many suggestions the current run has written so far.
    public private(set) var describedCount = 0
    public private(set) var describeAllTotal = 0
    public private(set) var describeAllError: String?
    /// Set when the person stops the run early; the suggestions already
    /// written stay, which is the only behaviour that makes Cancel worth
    /// pressing.
    private var describeAllCancelled = false
    /// Set while the person steps through the suggestions one image after
    /// another; closing the editor on one opens the next.
    public private(set) var isReviewingSuggestions = false
    /// The attachment whose editor was last opened, so its closing can tell
    /// whether the person decided on it or stopped.
    private var lastEditedAltTextID: String?

    /// Suggests a description for every image that has neither a
    /// description nor a suggestion, one at a time.
    ///
    /// Sequential rather than concurrent on purpose: the language model is the
    /// scarce resource, four at once queues behind it anyway and reports a
    /// single failure for four attempts.
    public func describeAllImages(environment: AppEnvironment) async {
        guard !isDescribingAll else { return }
        let pending = uploader.attachments.filter {
            $0.type == .image && !$0.hasAltText && altTextSuggestions[$0.id] == nil
        }
        guard !pending.isEmpty else { return }

        isDescribingAll = true
        describedCount = 0
        describeAllTotal = pending.count
        describeAllError = nil
        describeAllCancelled = false
        defer { isDescribingAll = false }

        for attachment in pending {
            if describeAllCancelled { break }

            guard let url = attachment.displayImageURL,
                let (data, _) = try? await URLSession.cookieless.data(from: url)
            else {
                describeAllError = String(
                    localized: "Couldn't read that image.", bundle: .module,
                    comment: "Alt text generation failure")
                continue
            }

            do {
                let generated = try await environment.intelligence.describeImage(data)
                guard AltTextGuidance.looksAcceptable(generated) else {
                    describeAllError = String(
                        localized: "One description didn't come out usable.",
                        bundle: .module, comment: "Alt text generation rejected")
                    continue
                }
                suggest(generated, for: attachment.id)
            } catch {
                // One picture that could not be described does not undo the
                // ones that were: the run continues and says so at the end.
                describeAllError = String(
                    localized: "One description couldn't be generated.",
                    bundle: .module, comment: "Alt text generation failure")
                continue
            }

            describedCount += 1
        }
    }

    /// Stops a run after the image it is on. Suggestions already written
    /// stay for review.
    public func cancelDescribeAll() {
        describeAllCancelled = true
    }

    /// Keeps a generated description as a suggestion for review. Only an
    /// image still without a description of its own gets one.
    func suggest(_ text: String, for attachmentID: String) {
        guard attachments.first(where: { $0.id == attachmentID })?.hasAltText != true else {
            return
        }
        altTextSuggestions[attachmentID] = text
    }

    /// The description the person settled on — typed, edited from a
    /// suggestion, or a suggestion accepted as it is — which is the only way
    /// generated text reaches the server.
    ///
    /// The suggestion is settled at once, before the editor's closing asks
    /// what to open next; the upload follows, and the task is returned for
    /// whoever needs to wait for it.
    @discardableResult
    public func saveDescription(_ text: String, for attachmentID: String) -> Task<Void, Never> {
        altTextSuggestions[attachmentID] = nil
        let uploader = uploader
        return Task { await uploader.updateDescription(text, for: attachmentID) }
    }

    /// Throws a suggestion away; the image is as undescribed as before.
    public func discardSuggestion(for attachmentID: String) {
        altTextSuggestions[attachmentID] = nil
    }

    /// Opens the editor on an attachment, with its suggestion if it has one.
    public func editDescription(of attachment: MediaAttachment) {
        lastEditedAltTextID = attachment.id
        isShowingAltTextFor = attachment
    }

    /// Steps through the waiting suggestions, starting with the first.
    public func reviewSuggestions() {
        guard let first = attachmentsAwaitingReview.first else { return }
        isReviewingSuggestions = true
        editDescription(of: first)
    }

    /// Called when the editor closes. While reviewing, a decision on one
    /// image opens the next; closing with the suggestion still undecided
    /// (Cancel) is the person stopping, and the review stops with them.
    public func altTextEditorDidClose() {
        guard isReviewingSuggestions else { return }
        let decided = lastEditedAltTextID.map { altTextSuggestions[$0] == nil } ?? false
        guard decided, let next = attachmentsAwaitingReview.first else {
            isReviewingSuggestions = false
            return
        }
        editDescription(of: next)
    }

    // MARK: - The alt-text coach

    /// Whether Post should stop to say something has no description: the
    /// setting is on, it has not said so for this post yet, and there is
    /// something undescribed.
    ///
    /// A suggestion still waiting for review asks again — even after the
    /// reminder has been shown once, and with the reminder switched off:
    /// the person asked this device for a description, and posting would
    /// silently leave it behind. "Post anyway" is still one tap away, so it
    /// remains a reminder rather than a gate (docs/07 §4).
    nonisolated static func shouldNudge(
        enabled: Bool, alreadyNudged: Bool, attachments: [MediaAttachment],
        awaitingReview: Set<String> = []
    ) -> Bool {
        let undescribed = attachments.filter { !$0.hasAltText }
        guard !undescribed.isEmpty else { return false }
        if undescribed.contains(where: { awaitingReview.contains($0.id) }) { return true }
        return enabled && !alreadyNudged
    }

    /// The first attachment still without a description, for "Add a
    /// description" to open.
    public var firstUndescribedAttachment: MediaAttachment? {
        attachments.first { !$0.hasAltText }
    }

    public enum QuotePolicy: String, CaseIterable, Identifiable, Sendable {
        case `public`, followers, nobody
        public var id: String { rawValue }
    }

    /// A place: one the server knows, or a new name to make one from.
    public enum ComposerPlace: Hashable, Sendable {
        case known(Place)
        case new(name: String, country: String)

        public var displayName: String {
            switch self {
            case .known(let place): place.displayName
            case .new(let name, let country):
                country.isEmpty ? name : "\(name), \(country)"
            }
        }
    }

    public private(set) var replyTo: Status?
    public let uploader: ComposerUploader
    /// Segments after the first, posted as a chain (docs/07 §5).
    public var threadSegments: [String] = []
    public let session: AccountSession
    private var idempotencyKey = UUID().uuidString
    private var postedSegmentCount = 0
    /// How far a thread got before something failed: how many of its posts
    /// are out, and the last one's id. Set, the next attempt — here or from
    /// the send queue — continues from there and never posts the first one
    /// again (docs/07 §5).
    private var threadProgress: (posted: Int, lastID: String)?
    /// Where the text in the box sits in its thread: 0 for a new post, more
    /// for a reopened thread whose first posts already went out.
    private var threadBasePosition = 0
    /// The team account a reopened draft posts as, matched once the teams
    /// have loaded.
    private var restoredPostAsHandle: String?
    public private(set) var draftID = UUID()
    /// Set once the post is out (or scheduled): from then on there is no
    /// draft to save, whatever the composer still shows.
    private var hasPosted = false
    /// Whether this composer has saved its draft, so emptying the box and
    /// leaving takes that draft away again.
    private var hasSavedDraft = false
    /// When the store recorded this composer's last save, to tell whether the
    /// draft has been saved, posted or deleted elsewhere since.
    private var savedAt: Date?
    /// What failed to go out for a reason that says nothing about the post,
    /// and so waits for the send queue; nil when nothing waits.
    private var waitingContent: DraftSnapshot?
    /// What the store holds on the send queue for this composer, as last
    /// saved there.
    private var queuedContent: DraftSnapshot?
    private var completionTask: Task<Void, Never>?
    /// The token `completions` are for, or are being fetched for.
    private var completionToken: ComposerCompletion.Token?

    /// The status being edited, where this composer is editing one.
    public private(set) var editingStatus: Status?
    /// The edit as it opened, to tell whether anything has changed.
    private var editBaseline: EditState?
    /// Whether the post is marked sensitive on its own account, apart from
    /// any warning: carried from the post an edit or a redraft started from,
    /// or from a draft. Nil for the account's default.
    private var ownSensitive: Bool?

    /// The post a delete & redraft started from. It is deleted only once the
    /// new one has posted, so a redraft that fails loses nothing (docs/07 §8).
    public private(set) var redrafting: Status?

    /// What a reopened draft or a redraft knows only by id. The ids are what
    /// the post needs; the statuses are fetched in `prepare()` for show.
    private var restoredReplyToID: String?
    private var restoredQuotedID: String?
    private var pendingMediaIDs: [String] = []
    /// Uploads a reopened draft could not look up, kept by id so they still
    /// go out with the post.
    private var unresolvedMediaIDs: [String] = []
    /// A reopened draft or a redraft already says what it wants; the account
    /// defaults that `prepare()` applies to a fresh post would overwrite it.
    private var isRestored = false
    private var isPrepared = false
    /// What `prepare()` chose from the account's defaults, so moving the post
    /// to another account can tell a choice the person made from a default
    /// that should become the other account's.
    private var preparedVisibility: Visibility?
    private var preparedLanguage: String??
    /// The warning a reply opened with, which is the answered post's.
    private var preparedSpoilerText = ""
    /// Set once the post has moved to another of the person's accounts: this
    /// composer is done with, and has no draft left to save.
    private var hasMovedAway = false

    public init(session: AccountSession, replyTo: Status? = nil, quoting: Status? = nil) {
        self.session = session
        self.replyTo = replyTo
        self.quoting = quoting
        self.uploader = ComposerUploader(session: session)
    }

    public init(session: AccountSession, editing status: Status, source: StatusSource) {
        self.session = session
        self.replyTo = nil
        self.quoting = nil
        self.language = status.language
        self.uploader = ComposerUploader(session: session)
        self.editingStatus = status
        self.text = source.text
        self.spoilerText = source.spoilerText
        self.showsContentWarningField = !source.spoilerText.isEmpty
        self.visibility = status.visibility
        // A warning hides the media whatever the post itself says, so with
        // one the post's own mark cannot be known; taking the warning off
        // then falls back to the account's default, as the web's does.
        self.ownSensitive = source.spoilerText.isEmpty ? status.sensitive : nil
        if let poll = status.poll {
            self.pollOptions = poll.options.map(\.title)
            self.pollMultiple = poll.multiple
            self.pollHideTotals = PollRules.hidesTotals(poll)
            self.keepsPollEnd = true
        }
        uploader.restore(status.mediaAttachments, attachedToPost: true)
        self.editBaseline = editState
    }

    /// Reopens a saved draft as it was left, under the same id — saving it
    /// again replaces it rather than adding a second copy.
    public init(session: AccountSession, draft: DraftSnapshot) {
        self.session = session
        self.replyTo = nil
        self.quoting = nil
        self.uploader = ComposerUploader(session: session)
        self.isRestored = true
        self.draftID = draft.id
        self.restoredReplyToID = draft.inReplyToID
        self.restoredQuotedID = draft.quotedID
        self.pendingMediaIDs = draft.uploadedMediaIDs
        self.text = draft.text
        self.spoilerText = draft.spoilerText
        self.showsContentWarningField = !draft.spoilerText.isEmpty
        self.visibility = draft.visibility
        self.language = draft.language
        self.scheduledAt = draft.scheduledAt
        self.pollOptions = draft.pollOptions
        self.pollMultiple = draft.pollMultiple
        self.pollExpiresIn = draft.pollExpiresIn ?? PollRules.defaultDuration
        self.pollHideTotals = draft.pollHideTotals
        self.threadSegments = draft.threadSegments
        self.quotePolicy = draft.quotePolicy.flatMap(QuotePolicy.init(rawValue:)) ?? .public
        self.replyPolicy = draft.replyPolicy.flatMap(ReplyPolicy.init(rawValue:)) ?? .everyone
        self.marksAsAIGenerated = draft.marksAsAIGenerated
        if let placeID = draft.placeID {
            self.place = .known(
                Place(id: placeID, name: draft.placeName ?? "", country: draft.placeCountry))
        } else if let name = draft.placeName {
            self.place = .new(name: name, country: draft.placeCountry ?? "")
        }
        self.restoredPostAsHandle = draft.postAs
        self.cardBackgroundID = draft.cardBackgroundID
        self.videoTitle = draft.videoTitle ?? ""
        self.videoCategory = draft.videoCategory ?? ""
        self.videoLicence = draft.videoLicence ?? ""
        // A thread that already went out in part: this draft is its next
        // segment, already replying to the last one that made it, and it
        // keeps its place in the thread for its key and its numbering.
        self.threadBasePosition = draft.threadPosition
        // After the text: the same words keep the same key, so a send that
        // may already have landed is recognised by the server, not repeated.
        self.idempotencyKey = draft.idempotencyKey
        self.ownSensitive = draft.spoilerText.isEmpty ? draft.sensitive : nil
        // Opened from the queue: closed again untouched, it goes back there.
        if draft.queuedForSend { waitingContent = draftContent }
    }

    /// Delete & redraft: a fresh composer holding what the post said, from
    /// `/source` rather than the rendered HTML.
    public init(session: AccountSession, redrafting status: Status, source: StatusSource) {
        self.session = session
        self.replyTo = nil
        self.quoting = nil
        self.uploader = ComposerUploader(session: session)
        self.isRestored = true
        self.redrafting = status
        self.restoredReplyToID = status.inReplyToID
        self.restoredQuotedID = status.quoteID
        self.text = source.text
        self.spoilerText = source.spoilerText
        self.showsContentWarningField = !source.spoilerText.isEmpty
        self.visibility = status.visibility
        self.language = status.language
        self.ownSensitive = source.spoilerText.isEmpty ? status.sensitive : nil
        if let poll = status.poll {
            self.pollOptions = poll.options.map(\.title)
            self.pollMultiple = poll.multiple
            self.pollHideTotals = PollRules.hidesTotals(poll)
            // As long as the first one ran, from when the new post goes out.
            if let end = poll.expiresAt {
                self.pollExpiresIn = PollRules.closestDuration(
                    to: Int(min(max(end.timeIntervalSince(status.createdAt), 0), 1e9)),
                    within: limits)
            }
        }
        self.quotePolicy =
            status.quoteApprovalPolicy.flatMap(QuotePolicy.init(rawValue:)) ?? .public
        uploader.restore(status.mediaAttachments, attachedToPost: true)
    }
    public var title: String {
        if editingStatus != nil {
            return String(localized: "Edit post", bundle: .module, comment: "Composer title")
        }
        if redrafting != nil {
            return String(localized: "Redraft", bundle: .module, comment: "Composer title")
        }
        if replyTo != nil || restoredReplyToID != nil {
            return String(localized: "Reply", bundle: .module, comment: "Composer title")
        }
        if quoting != nil || restoredQuotedID != nil {
            return String(localized: "Quote", bundle: .module, comment: "Composer title")
        }
        return String(localized: "New post", bundle: .module, comment: "Composer title")
    }

    /// Uploads first, then library pictures, in the order they were added.
    public var attachments: [MediaAttachment] { uploader.attachments + libraryAttachments }

    public var limits: ServerLimits { session.capabilities.limits }

    public var capabilities: ServerCapabilities { session.capabilities }

    public var isNextcloud: Bool { session.capabilities.isNextcloudSocial }

    /// The account's default language, offered first in the picker.
    public var defaultLanguage: String? { session.settings.defaultLanguage }

    /// Quote posts, where the server has them.
    public var canQuote: Bool { capabilities.quotePosts || isNextcloud }

    public var hasPoll: Bool { !pollOptions.isEmpty }

    /// Whether these words are short enough, and alone enough, to be a card.
    public var canBeCard: Bool {
        editingStatus == nil
            && TextCard.fits(text, attachments: attachments.count, hasPoll: hasPoll)
    }

    public var canAddMedia: Bool {
        attachmentIDs.count < limits.maxMediaAttachments && !hasPoll
    }

    public var hasVideoAttachment: Bool {
        attachments.contains { $0.type.isPlayable }
    }

    /// The composer's own removal, since a library picture is not the
    /// uploader's to forget.
    public func removeAttachment(_ id: String) {
        uploader.remove(id)
        libraryAttachments.removeAll { $0.id == id }
        focalPoints[id] = nil
        altTextSuggestions[id] = nil
    }

    // MARK: - Nextcloud extras

    /// Attaches a picture from the instance's GIF library.
    public func attachLibraryPicture(_ entry: GIFEntry) async {
        guard canAddMedia else { return }
        libraryAttachmentsInFlight += 1
        defer { libraryAttachmentsInFlight -= 1 }
        do {
            let attachment = try await session.client.decode(
                MediaAttachment.self,
                from: Endpoint.gifs.attach(slug: entry.slug, description: entry.title))
            libraryAttachments.append(attachment)
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Couldn't attach that picture.", bundle: .module,
                    comment: "GIF attach failed")
        }
    }

    /// Saves the point a cropped preview keeps in frame, in −1…1.
    public func setFocalPoint(_ point: CGPoint, for attachment: MediaAttachment) async {
        focalPoints[attachment.id] = point
        do {
            _ = try await session.client.send(
                Endpoint.mediaExtra.updateFocus(
                    attachment.id, x: point.x, y: point.y, description: attachment.description))
        } catch {
            await session.handle(error)
        }
    }

    /// Inserts a custom emoji as `:shortcode:` at the end of the text.
    public func insert(emoji: CustomEmoji) {
        let needsSpace = !(text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n"))
        text += (needsSpace ? " " : "") + ":\(emoji.shortcode): "
    }

    public func insert(snippet: String) {
        let needsSpace = !(text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n"))
        text += (needsSpace ? " " : "") + snippet
    }

    private func loadTeams() async {
        guard isNextcloud else { return }
        teams =
            (try? await session.client.decode(TeamList.self, from: Endpoint.teams.all))?.teams ?? []
        if let handle = restoredPostAsHandle, postAs == nil {
            postAs = teams.first { $0.handle == handle }
        }
    }

    public var isThread: Bool { !threadSegments.isEmpty }

    public func addThreadSegment() { threadSegments.append("") }

    public func removeThreadSegment(at index: Int) {
        guard threadSegments.indices.contains(index) else { return }
        threadSegments.remove(at: index)
    }

    public func prepare() async {
        // Whatever sync brings in for this draft waits until this composer
        // has closed and saved it (docs/14 §7).
        DraftSync.shared.noteOpen(draftID, by: self)
        // Quitting saves what this composer holds (`OpenComposers`).
        OpenComposers.note(self)
        // An edit already carries everything from `/source`; re-deriving the
        // defaults here would overwrite what the person wrote.
        guard editingStatus == nil, !isPrepared else { return }
        // Once: a full-screen cover such as the camera takes the composer off
        // screen and back, which starts its task again, and the defaults
        // below would undo what the person has chosen since.
        isPrepared = true
        if isRestored {
            await restoreContext()
            await loadTeams()
            return
        }

        visibility =
            replyTo.map {
                // A reply can never be less restrictive than what it answers.
                $0.replyVisibility(default: session.settings.defaultVisibility)
            } ?? session.settings.defaultVisibility

        showsContentWarningField = session.settings.alwaysShowContentWarningField
        // A reply goes out behind the warning of what it answers, as the
        // quick reply, the lock screen's and the watch's do.
        if let warning = replyTo?.displayed.spoilerText,
            replyTo?.displayed.hasContentWarning == true,
            spoilerText.isEmpty
        {
            spoilerText = warning
            preparedSpoilerText = warning
            showsContentWarningField = true
        }
        language = session.settings.defaultLanguage
        preparedVisibility = visibility
        preparedLanguage = .some(language)

        // Before anything waits on the network, and only into an empty box:
        // by the time the teams answer the person may have started typing,
        // and the mentions must not land on top of that.
        if let replyTo, text.isEmpty {
            let handles = replyTo.replyMentions(excluding: session.snapshot.handle)
            if !handles.isEmpty {
                text = handles.map { "@\($0)" }.joined(separator: " ") + " "
            }
        }

        await loadTeams()
    }

    /// Fetches what a restored composer knows only by id: the post it
    /// answers, the post it quotes, and its uploads' previews.
    ///
    /// An upload that was never attached is swept by the server after a while
    /// (about a day on Mastodon), so a draft can outlive its media. Those are
    /// dropped with a word rather than sent: a post naming an id the server no
    /// longer has is refused whole.
    private func restoreContext() async {
        if replyTo == nil, let id = restoredReplyToID {
            replyTo = try? await session.client.decode(
                Status.self, from: Endpoint.statuses.status(id))
        }
        if quoting == nil, let id = restoredQuotedID {
            quoting = try? await session.client.decode(
                Status.self, from: Endpoint.statuses.status(id))
        }

        guard !pendingMediaIDs.isEmpty else { return }
        var restored: [MediaAttachment] = []
        // Settled together at the end: until then every id is still one of
        // `pendingMediaIDs`, and must not be listed twice.
        var unresolved: [String] = []
        for id in pendingMediaIDs {
            do {
                restored.append(
                    try await session.client.decode(
                        MediaAttachment.self, from: Endpoint.media.attachment(id)))
            } catch APIError.notFound {
                continue
            } catch {
                // Not known to be gone — offline, say. Keep the id: the post
                // will tell, and a draft that silently lost its pictures
                // because the network blinked would be worse.
                unresolved.append(id)
            }
        }
        let expired = pendingMediaIDs.count - restored.count - unresolved.count
        pendingMediaIDs = []
        unresolvedMediaIDs = unresolved
        uploader.restore(restored)
        if expired > 0 {
            errorMessage = String(
                AttributedString(
                    localized:
                        "^[\(expired) attachment](inflect: true) expired on your server. Add it again to post it.",
                    bundle: .module, comment: "Reopened draft whose uploads the server has removed"
                ).characters)
        }
    }

    // MARK: - Content warning

    /// The warning the post carries. One whose field was closed is not sent,
    /// not counted and not saved in a draft; its words are kept, and opening
    /// the field brings them back.
    public var activeSpoilerText: String { showsContentWarningField ? spoilerText : "" }

    /// The warning as the person's own work, for asking before it is swiped
    /// away: one that only came along with the post being answered is not.
    var ownSpoilerText: String {
        activeSpoilerText == preparedSpoilerText ? "" : activeSpoilerText
    }

    /// Whether the post's media are covered: behind a warning always.
    private var isSensitive: Bool {
        !activeSpoilerText.isEmpty || (ownSensitive ?? session.settings.defaultSensitive)
    }

    // MARK: - Character counting

    /// Delegates to `CharacterCount`, which keeps the URL flat rate and the
    /// grapheme-vs-UTF-16 trap in one tested place.
    public var remainingCharacters: Int? {
        CharacterCount.remaining(text: text, spoilerText: activeSpoilerText, limits: limits)
    }

    /// What is left in one of the posts that follow, its warning and its
    /// number counted; nil for an empty one, which is not posted.
    public func remainingCharacters(inSegment index: Int) -> Int? {
        guard threadSegments.indices.contains(index), !Self.isBlank(threadSegments[index])
        else { return nil }
        let before = threadSegments[..<index].count { !Self.isBlank($0) }
        return CharacterCount.remaining(
            text: numbered(
                threadSegments[index],
                position: threadBasePosition + postedSegmentCount + 1 + before),
            spoilerText: activeSpoilerText, limits: limits)
    }

    nonisolated static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The one gate every way of posting goes through — the button, the
    /// keyboard shortcut, and `post()` itself.
    public var canPost: Bool {
        guard !isPosting, !isUploading else { return false }
        guard (remainingCharacters ?? 0) >= 0 else { return false }
        // A poll the server would refuse is held here, where the editor can
        // say why, rather than refused with the whole post.
        guard pollProblem == nil else { return false }
        // Each post of a thread is refused on its own, after the ones before
        // it are out.
        guard
            editingStatus != nil
                || threadSegments.indices.allSatisfy({
                    (remainingCharacters(inSegment: $0) ?? 0) >= 0
                })
        else { return false }
        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasText || !attachmentIDs.isEmpty || quoting != nil || restoredQuotedID != nil
    }

    /// Every attachment the post carries: those on show, and a reopened
    /// draft's uploads known only by id — not yet looked up, or not found
    /// for want of a network.
    private var attachmentIDs: [String] {
        attachments.map(\.id) + unresolvedMediaIDs + pendingMediaIDs
    }

    public var visibilitySymbol: String {
        switch visibility {
        case .public: "globe"
        case .unlisted: "eye.slash"
        case .private: "lock"
        case .direct: "at"
        case .unknownCase: "questionmark"
        }
    }

    // MARK: - Poll

    public func togglePoll() {
        if hasPoll {
            pollOptions = []
        } else {
            pollOptions = ["", ""]
            keepsPollEnd = false
            pollExpiresIn = PollRules.closestDuration(to: pollExpiresIn, within: limits)
        }
    }

    /// The durations this server accepts, from five minutes to seven days
    /// within its `min_expiration` and `max_expiration`.
    public var pollDurations: [Int] { PollRules.durations(within: limits) }

    /// Why the poll cannot be posted as it stands, if it cannot.
    var pollProblem: PollRules.Problem? {
        // The server took the poll of the post being edited as it is.
        if editedPoll != nil, !changesPollChoices { return nil }
        return hasPoll ? PollRules.problem(options: pollOptions, limits: limits) : nil
    }

    public func addPollOption() {
        guard pollOptions.count < limits.maxPollOptions else { return }
        pollOptions.append("")
    }

    /// The poll of the post being edited, as it is on the server.
    private var editedPoll: Poll? { editingStatus?.poll }

    /// Whether the edit asks for other choices, or another way of choosing —
    /// what makes the server throw the votes away.
    private var changesPollChoices: Bool {
        guard let editedPoll else { return false }
        return pollOptions.filter { !$0.isEmpty } != editedPoll.options.map(\.title)
            || pollMultiple != editedPoll.multiple
    }

    /// Whether the poll can be changed here. Aloha Social leaves the poll of
    /// an edited post alone whatever the edit says.
    public var canEditPoll: Bool { editingStatus == nil || !isNextcloud }

    /// What saving an edit does to the poll and its votes.
    enum PollEditConsequence: Hashable {
        case removesPoll
        case resetsVotes
        /// A poll that has ended is open again for this many seconds.
        case reopens(Int)
    }

    var pollEditConsequences: [PollEditConsequence] {
        guard let editedPoll, canEditPoll else { return [] }
        if pollOptions.allSatisfy(\.isEmpty) { return [.removesPoll] }
        var consequences: [PollEditConsequence] = []
        if changesPollChoices { consequences.append(.resetsVotes) }
        if PollRules.hasEnded(editedPoll) { consequences.append(.reopens(pollDurationToSend)) }
        return consequences
    }

    /// Snapped to what this server accepts: a draft from another server, or
    /// one saved before the bounds were known, may hold a duration this one
    /// would refuse.
    private var pollDurationToSend: Int {
        if keepsPollEnd, let editedPoll {
            return PollRules.remainingDuration(of: editedPoll, within: limits)
        }
        return PollRules.closestDuration(to: pollExpiresIn, within: limits)
    }

    // MARK: - Editing

    /// Everything an edit can change, to compare with how it opened.
    private struct EditState: Equatable {
        var content: DraftSnapshot
        var media: [StatusPost.MediaAttribute]
        var keepsPollEnd: Bool
    }

    private var editState: EditState {
        var content = draftContent
        // New with every keystroke, also one taken back.
        content.idempotencyKey = ""
        return EditState(content: content, media: mediaAttributes, keepsPollEnd: keepsPollEnd)
    }

    /// Whether this is an edit that closing would throw something of away:
    /// words, warning, audience, media or their descriptions, the poll.
    public var hasEdits: Bool {
        editingStatus != nil && (editState != editBaseline || isUploading)
    }

    // MARK: - Autocomplete

    private func updateCompletions() {
        let token = ComposerCompletion.token(in: text, cursor: cursorOffset)
        guard token != completionToken else { return }
        completionTask?.cancel()
        // Those on show go on being right while the same word grows; for
        // another word they would put the wrong name in its place.
        if token?.start != completionToken?.start || token?.prefix != completionToken?.prefix,
            !completions.isEmpty
        {
            completions = []
        }
        completionToken = token
        guard let token else { return }

        completionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            let found = await self.fetchCompletions(for: token)
            guard !Task.isCancelled else { return }
            self.completions = found
        }
    }

    private func fetchCompletions(for token: ComposerCompletion.Token) async -> [String] {
        do {
            if token.prefix == "@" {
                // This route specifically: no client substitutes /api/v2/search
                // for it, and Nextcloud Social serves it because a composer
                // needs it (docs/07 §2).
                let accounts = try await session.client.decode(
                    LossyArray<Account>.self,
                    from: Endpoint.accounts.search(token.query, limit: 6))
                return accounts.elements.map { "@\($0.acct)" }
            } else {
                let results = try await session.client.decode(
                    SearchResults.self,
                    from: Endpoint.search.search(token.query, type: "hashtags", limit: 6))
                return results.hashtags.map { "#\($0.name)" }
            }
        } catch {
            return []
        }
    }

    /// Puts a suggestion in place of the word at the cursor, and leaves
    /// `cursorOffset` behind it.
    public func apply(completion: String) {
        let result = ComposerCompletion.applying(completion, to: text, cursor: cursorOffset)
        text = result.text
        cursorOffset = result.cursorOffset
        completions = []
    }

    // MARK: - Posting

    /// Draws the card and uploads it, with the words as its description so a
    /// reader using a screen reader gets the post rather than "image".
    private func uploadCard(backgroundID: String) async -> String? {
        do {
            return try await Self.uploadCard(
                text: text, backgroundID: backgroundID, session: session)
        } catch {
            await session.handle(error)
            return nil
        }
    }

    /// The card for `text` on `backgroundID`, uploaded; nil where it cannot be
    /// drawn. Shared with the send queue, which draws a queued card the same
    /// way the composer would have.
    static func uploadCard(
        text: String, backgroundID: String, session: AccountSession
    ) async throws -> String? {
        #if canImport(ImageIO)
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let backgrounds = TextCard.backgrounds(
                accountHue: Monogram.hue(for: session.snapshot.qualifiedHandle))
            let background = backgrounds.first { $0.id == backgroundID } ?? backgrounds[0]
            guard let data = TextCard.render(text: words, background: background) else {
                return nil
            }
            let attachment = try await session.client.decode(
                MediaAttachment.self,
                from: Endpoint.media.upload(
                    data: data, filename: "card.png", mimeType: "image/png",
                    description: words, v2: true))
            return attachment.id
        #else
            return nil
        #endif
    }

    /// The hashtag the server reads as "made with AI", once. A post that
    /// already carries one of the server's own tags is left as it is.
    nonisolated static let aiGeneratedTag = "AIgenerated"

    nonisolated static func labelledAsAIGenerated(_ text: String) -> String {
        let known = ["#aigenerated", "#madewithai", "#ai", "#genai"]
        let words = text.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        if words.contains(where: { word in known.contains(String(word)) }) { return text }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "#\(aiGeneratedTag)" : "\(trimmed)\n\n#\(aiGeneratedTag)"
    }

    @discardableResult
    public func post(skippingAltTextCheck: Bool = false) async -> Bool {
        // Out already, or somebody else's to send now.
        if hasPosted { return true }
        guard canPost, !hasMovedAway else { return false }

        if !skippingAltTextCheck,
            Self.shouldNudge(
                enabled: session.settings.warnAboutMissingAltText,
                alreadyNudged: hasNudgedAboutAltText, attachments: attachments,
                awaitingReview: Set(altTextSuggestions.keys))
        {
            hasNudgedAboutAltText = true
            isShowingAltTextWarning = true
            return false
        }

        if scheduledAt != nil, editingStatus == nil, hasThreadSegments {
            errorMessage = Self.threadCannotBeScheduled
            return false
        }

        isPosting = true
        defer { isPosting = false }

        // One sender at a time: closed with the post still on its way, this
        // composer must not have the queue send it as well.
        let claimedID = draftID
        guard SendQueue.claim(claimedID) else {
            errorMessage = SendQueue.isBeingSent
            return false
        }
        defer { SendQueue.release(claimedID) }

        switch await sendQueueTook() {
        case .nothing:
            break
        case .thisPost:
            // Sent from the queue while the composer stayed open: the post
            // is out, and Post only closes.
            return true
        case .earlierVersion:
            // Said before anything goes out, or what reads as one post here
            // would be two on the server without a word.
            await saveDraftIfNeeded()
            return false
        }

        // First of all: without its pictures there is no new post, and the
        // original must stay.
        if redrafting != nil, threadProgress == nil {
            let copies = await uploader.copyFromPost(focalPoints: focalPoints)
            for (old, new) in copies.moved {
                if let point = focalPoints.removeValue(forKey: old) { focalPoints[new] = point }
            }
            guard copies.complete else {
                errorMessage = String(
                    localized:
                        "The original's attachments couldn't be copied, so nothing was posted. The original is still there.",
                    bundle: .module, comment: "Redraft: the attachments could not be uploaded again"
                )
                return false
            }
        }

        // The games are played here, once, and what travels is their result.
        // Rolling in the view would re-roll on every redraw; rolling on the
        // server would let the same post say two different things.
        let played = ComposerCommands.resolve(text)
        playedGames = played.results

        // The card is drawn from what was typed rather than from what the dice
        // said: a card is a short thought on colour, and a rolled die on one
        // would be a picture of a number. A thread whose first post is
        // already out has nothing left to draw.
        var cardAttachmentID: String?
        if threadProgress == nil, let backgroundID = cardBackgroundID, canBeCard {
            guard let id = await uploadCard(backgroundID: backgroundID) else {
                // The web refuses too. A card that could not be drawn must not
                // quietly become a plain post the writer did not choose.
                errorMessage = String(
                    localized: "The card couldn't be drawn, so nothing was posted.",
                    bundle: .module, comment: "Composer card failure")
                return false
            }
            cardAttachmentID = id
        }

        var draft = StatusPost(
            text: played.text,
            visibility: visibility,
            spoilerText: activeSpoilerText.isEmpty ? nil : activeSpoilerText,
            sensitive: isSensitive,
            language: language ?? session.settings.defaultLanguage,
            inReplyToID: replyTo?.id ?? restoredReplyToID,
            mediaIDs: cardAttachmentID.map { [$0] } ?? attachmentIDs,
            pollOptions: pollOptions.filter { !$0.isEmpty },
            pollExpiresIn: pollDurationToSend,
            pollMultiple: pollMultiple,
            pollHideTotals: pollHideTotals,
            scheduledAt: scheduledAt,
            idempotencyKey: draftSnapshot.idempotencyKey(
                forPosition: threadBasePosition, text: text)
        )
        draft.quotedID = quoting?.id ?? restoredQuotedID
        if editingStatus != nil {
            draft.mediaAttributes = mediaAttributes
        }
        if canQuote, quotePolicy != .public {
            draft.quotePolicy = quotePolicy.rawValue
        }
        if isNextcloud, editingStatus == nil, replyPolicy != .everyone {
            draft.replyPolicy = replyPolicy
        }
        if isNextcloud, marksAsAIGenerated {
            draft.text = Self.labelledAsAIGenerated(draft.text)
        }
        switch place {
        case .known(let known):
            draft.placeID = known.id
        case .new(let name, let country):
            draft.placeName = name
            draft.placeCountry = country.isEmpty ? nil : country
        case nil:
            break
        }
        // Teams that did not load still leave the draft posting as the team
        // it was written for, never quietly as the person.
        draft.postAs = postAs?.handle ?? restoredPostAsHandle
        if hasVideoAttachment {
            draft.videoTitle = videoTitle.isEmpty ? nil : videoTitle
            draft.videoCategory = videoCategory.isEmpty ? nil : videoCategory
            draft.videoLicence = videoLicence.isEmpty ? nil : videoLicence
        }

        // The upload's Live Activity follows the post through to the end: an
        // upload that finished is not yet a post that went out.
        UploadActivityController.shared.posting()
        do {
            var parentID: String
            if let progress = threadProgress {
                // The first post went out on an earlier attempt; only the
                // rest of the thread is left.
                parentID = progress.lastID
            } else {
                let posted: Status
                if let editingStatus {
                    posted = try await session.client.decode(
                        Status.self, from: Endpoint.composing.edit(editingStatus.id, draft))
                } else {
                    if previousAttemptMayHaveLanded, draft.scheduledAt == nil,
                        let landed = await alreadyPosted(draft)
                    {
                        posted = landed
                    } else {
                        // One request, decoded twice: the status, and the one
                        // extra flag Nextcloud Social adds when a moderator
                        // must look first.
                        let response = try await session.client.send(
                            Endpoint.composing.post(draft))
                        switch try PostResponse(
                            decoding: response.data, scheduledAt: draft.scheduledAt)
                        {
                        case .scheduled(let scheduled):
                            // Nothing exists yet to show in a timeline or to
                            // hand to "posted": the server has the post and
                            // its time, and that is the whole of the success.
                            previousAttemptMayHaveLanded = false
                            scheduledFor = scheduled.scheduledAt
                            await finishPosting()
                            return true
                        case .posted(let status):
                            posted = status
                        }
                        let flags = try? AlohaJSON.decoder.decode(
                            ReviewFlags.self, from: response.data)
                        wasHeldForReview = flags?.heldForReview ?? false
                    }
                    previousAttemptMayHaveLanded = false
                    threadProgress = (threadBasePosition + 1, posted.id)
                }
                try? await session.timelineStore.updateStatus(
                    accountID: session.id, status: posted)
                if editingStatus == nil, !wasHeldForReview { session.notePosted(posted) }
                parentID = posted.id
            }

            // A failure part-way through a thread stops, keeps what posted, and
            // resumes from the failed segment — it must never double-post.
            if !threadSegments.isEmpty, editingStatus == nil {
                // An empty one is refused, and would leave the rest behind.
                threadSegments.removeAll(where: Self.isBlank)
                while let next = threadSegments.first {
                    let position = threadBasePosition + postedSegmentCount + 1
                    let segment = StatusPost(
                        text: ComposerCommands.resolve(
                            numbered(next, position: position)
                        ).text,
                        visibility: visibility,
                        spoilerText: activeSpoilerText.isEmpty ? nil : activeSpoilerText,
                        sensitive: isSensitive,
                        language: language ?? session.settings.defaultLanguage,
                        inReplyToID: parentID,
                        idempotencyKey: draftSnapshot.idempotencyKey(
                            forPosition: position, text: next))
                    let reply = try await session.client.decode(
                        Status.self, from: Endpoint.composing.post(segment))
                    parentID = reply.id
                    session.notePosted(reply)
                    threadSegments.removeFirst()
                    postedSegmentCount += 1
                    threadProgress = (position + 1, reply.id)
                }
            }
            await finishPosting()
            return true
        } catch {
            UploadActivityController.shared.postFailed()
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(localized: "Couldn't post that.", bundle: .module, comment: "Post failed")
            // The composer keeps everything intact so the person can retry.
            let isTransient = (error as? APIError)?.isTransient ?? false
            if editingStatus == nil, isTransient { previousAttemptMayHaveLanded = true }
            // Not an edit, which is no draft; nor a redraft: the queue would
            // post it and know nothing of the original that has to go, and
            // both would be out.
            waitingContent =
                isTransient && editingStatus == nil && redrafting == nil ? draftContent : nil
            await saveDraftIfNeeded()
            return false
        }
    }

    /// What every success ends with, a post made or a post scheduled: the
    /// draft goes, and so does the post a redraft started from.
    private func finishPosting() async {
        hasPosted = true
        waitingContent = nil
        queuedContent = nil
        threadProgress = nil
        try? await session.supportStore.deleteDraft(id: draftID)
        uploader.discardOriginals()
        // Only now: the original goes once its replacement exists — on the
        // server's schedule, for a scheduled one.
        if let redrafting {
            await StatusActions.delete(redrafting, session: session)
            self.redrafting = nil
        }
        UploadActivityController.shared.posted()
        // The breath of air Settings → Sound & touch promises. An edit
        // changes a post that is already out, so it goes quietly.
        if editingStatus == nil { Senses.shared.feel(.post) }
    }

    /// A scheduled post does not exist until its time, so the rest of a
    /// thread has nothing to reply to yet, and no server schedules a chain.
    /// Shared with the send queue, which refuses the same draft the same way.
    nonisolated static var threadCannotBeScheduled: String {
        String(
            localized: """
                A thread can't be scheduled. \
                Post it now, or schedule its first post on its own.
                """,
            bundle: .module, comment: "Composer refusal: scheduled post with thread segments")
    }

    /// Whether any thread segment has words in it; empty ones are dropped.
    private var hasThreadSegments: Bool {
        threadSegments.contains { !Self.isBlank($0) }
    }

    /// The post an attempt that timed out made after all, if it did: the same
    /// words, the same reply target and the same media, in the account's last
    /// few posts from the last quarter of an hour. Anything less certain than
    /// that posts again — a missing post is worse than a rare duplicate.
    private func alreadyPosted(_ draft: StatusPost) async -> Status? {
        let recent = try? await session.client.decode(
            LossyArray<Status>.self,
            from: Endpoint.timelines.timeline(
                .account(
                    id: session.snapshot.serverAccountID, includeReplies: true,
                    onlyMedia: false),
                limit: 5))
        let parser = StatusHTMLParser()
        let wanted = Self.normalised(draft.text)
        let cutoff = Date().addingTimeInterval(-15 * 60)
        return recent?.elements.first { status in
            status.createdAt >= cutoff
                && status.inReplyToID == draft.inReplyToID
                && Set(status.mediaAttachments.map(\.id)) == Set(draft.mediaIDs)
                && Self.normalised(parser.plainText(status.content)) == wanted
        }
    }

    /// Whitespace collapsed, because the server's HTML turns line breaks into
    /// paragraphs and the plain-text projection does not give them back as
    /// they were typed.
    private static func normalised(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The one field beyond the Status entity a post can come back with.
    private struct ReviewFlags: Decodable {
        var heldForReview: Bool?
        enum CodingKeys: String, CodingKey { case heldForReview = "held_for_review" }
    }

    /// Optional "2/5" numbering, appended at post time and off by default.
    private func numbered(_ text: String, position: Int) -> String {
        guard session.settings.appendThreadNumbering else { return text }
        let total =
            threadBasePosition + 1 + postedSegmentCount
            + threadSegments.count { !Self.isBlank($0) }
        return Self.numbered(text, position: position, total: total)
    }

    /// The numbering the composer and the send queue both write, so a thread
    /// that finishes from the queue counts the way it started.
    nonisolated static func numbered(_ text: String, position: Int, total: Int) -> String {
        "\(text)\n\n\(position + 1)/\(total)"
    }

    /// Descriptions and focal points for the attachments an edit keeps. Sent
    /// for each of them, changed or not: the server rewrites what it is given
    /// and an unchanged description is the same description.
    private var mediaAttributes: [StatusPost.MediaAttribute] {
        uploader.attachments.map { attachment in
            StatusPost.MediaAttribute(
                id: attachment.id, description: attachment.description,
                // `String(format:)` is not localised, which is what the wire
                // needs: a decimal comma would read as a third coordinate.
                focus: focalPoints[attachment.id].map {
                    String(format: "%.2f,%.2f", Double($0.x), Double($0.y))
                })
        }
    }

    /// Everything the send queue needs to post this exactly as written, or a
    /// reopened composer needs to show it as it was left.
    ///
    /// For a thread that already went out in part, it is what is left: the
    /// next segment, replying to the last post that made it — never the first
    /// post again.
    public var draftSnapshot: DraftSnapshot {
        var snapshot = DraftSnapshot(
            id: draftID, accountID: session.id, text: text, spoilerText: activeSpoilerText,
            visibility: visibility,
            sensitive: isSensitive,
            language: language ?? session.settings.defaultLanguage,
            inReplyToID: replyTo?.id ?? restoredReplyToID,
            // Library pictures are attachments like any other once made, so
            // their ids travel too.
            uploadedMediaIDs: attachmentIDs,
            pollOptions: pollOptions.filter { !$0.isEmpty },
            pollExpiresIn: hasPoll ? pollExpiresIn : nil, pollMultiple: pollMultiple,
            scheduledAt: scheduledAt, idempotencyKey: idempotencyKey,
            quotedID: quoting?.id ?? restoredQuotedID,
            quotePolicy: canQuote && quotePolicy != .public ? quotePolicy.rawValue : nil,
            threadSegments: threadSegments.filter { !Self.isBlank($0) })
        snapshot.threadPosition = threadBasePosition
        snapshot.pollHideTotals = hasPoll && pollHideTotals
        snapshot.replyPolicy =
            isNextcloud && replyPolicy != .everyone ? replyPolicy.rawValue : nil
        snapshot.marksAsAIGenerated = isNextcloud && marksAsAIGenerated
        switch place {
        case .known(let known):
            snapshot.placeID = known.id
            snapshot.placeName = known.name
            snapshot.placeCountry = known.country
        case .new(let name, let country):
            snapshot.placeName = name
            snapshot.placeCountry = country.isEmpty ? nil : country
        case nil:
            break
        }
        snapshot.postAs = postAs?.handle ?? restoredPostAsHandle
        snapshot.cardBackgroundID = canBeCard ? cardBackgroundID : nil
        if hasVideoAttachment {
            snapshot.videoTitle = videoTitle.isEmpty ? nil : videoTitle
            snapshot.videoCategory = videoCategory.isEmpty ? nil : videoCategory
            snapshot.videoLicence = videoLicence.isEmpty ? nil : videoLicence
        }
        if let progress = threadProgress {
            return snapshot.resuming(afterPosted: progress.posted, lastPostedID: progress.lastID)
        }
        return snapshot
    }

    /// `draftSnapshot` without the moment it was taken, so that two of them
    /// are equal exactly when the post is the same.
    public var draftContent: DraftSnapshot {
        var content = draftSnapshot
        content.updatedAt = .distantPast
        return content
    }

    /// Whether closing now would lose something — what a sheet asks before it
    /// lets a swipe take the composer away.
    public var hasUnsavedContent: Bool {
        editingStatus == nil ? !draftSnapshot.isEmpty : true
    }

    /// Saves the draft again once the uploads still going up have landed, so
    /// a file that finishes after the composer was closed joins the draft it
    /// was added to instead of going up for nothing. Saving is by the
    /// composer's draft id, so this replaces the save made on closing.
    public func saveDraftWhenUploadsSettle() async {
        guard uploader.activeUploads > 0 else { return }
        await uploader.uploadsSettled()
        // The draft may have been reopened from Drafts in the meantime, and
        // edited or posted there: that composer's version stands.
        if hasSavedDraft {
            guard let savedAt, !hasPosted, !hasMovedAway, editingStatus == nil else { return }
            var snapshot = draftSnapshot
            snapshot.queuedForSend = isQueuedForSend
            guard !snapshot.isEmpty else { return }
            _ = try? await session.supportStore.updateDraft(snapshot, ifUnchangedSince: savedAt)
        } else {
            // A file-only draft may have had nothing to save on dismissal.
            await saveDraftIfNeeded()
        }
    }

    /// Whether the post failed for want of a network, or a server that was
    /// not up to it, and goes out from the send queue once this composer has
    /// closed. Only as it was when it failed: any edit since makes it a post
    /// being written again, which nobody has pressed Post on.
    public var isQueuedForSend: Bool {
        guard let waitingContent, !hasPosted, !hasMovedAway, !isUploading else { return false }
        return waitingContent == draftContent
    }

    /// Takes the post off the send queue: closing keeps it in Drafts.
    public func keepAsDraft() { waitingContent = nil }

    /// Saves the draft, on the send queue for as long as it waits there
    /// unchanged and off it otherwise.
    public func saveDraftIfNeeded() async {
        // An edit is not a draft: the post exists, and a "draft" of it would
        // post a second copy when reopened. Nor is a post that went out.
        guard editingStatus == nil, !hasPosted, !hasMovedAway else { return }
        guard await sendQueueTook() != .thisPost else { return }
        let content = draftContent
        let isQueued = isQueuedForSend
        if !isQueued { waitingContent = nil }
        var snapshot = draftSnapshot
        snapshot.queuedForSend = isQueued

        guard !snapshot.isEmpty else {
            // Emptied since this composer saved it — on the way to the
            // background, say: the draft that save left goes too.
            if hasSavedDraft {
                try? await session.supportStore.deleteDraft(id: snapshot.id)
                hasSavedDraft = false
                queuedContent = nil
            }
            return
        }
        guard (try? await session.supportStore.saveDraft(snapshot)) != nil else { return }
        // A post that went out while this save was on its way — a save made
        // a moment after the last keystroke, and Post pressed in that moment
        // — deleted the draft before the save landed. It must not come back,
        // nor under the old account once the post has moved to another.
        guard !hasPosted, !hasMovedAway else {
            try? await session.supportStore.deleteDraft(id: snapshot.id)
            return
        }
        hasSavedDraft = true
        queuedContent = isQueued ? content : nil
        savedAt = (try? await session.supportStore.draft(id: snapshot.id))?.updatedAt
    }

    /// Whether the stored draft is no longer the one this composer last
    /// saved: gone — sent by the send queue, posted from another composer,
    /// deleted from Drafts — or saved since by something else, such as the
    /// queue keeping what is left of a thread or the same draft reopened and
    /// edited. This composer's copy is then out of date, and saving it would
    /// undo that.
    private func draftChangedElsewhere() async -> Bool {
        guard hasSavedDraft, let savedAt else { return false }
        // A store that cannot be read says nothing about the draft.
        let stored: DraftSnapshot?
        do { stored = try await session.supportStore.draft(id: draftID) } catch { return false }
        return stored?.updatedAt != savedAt
    }

    /// What the send queue did with the draft this composer left on it.
    private enum QueueOutcome {
        /// It is still there, or was never on the queue.
        case nothing
        /// It went out — or the start of its thread did, and the draft has
        /// moved on to what is left — and is what the composer still shows.
        case thisPost
        /// It went out, and the composer holds something else by now.
        case earlierVersion
    }

    /// Whether the send queue has dealt with this composer's queued draft
    /// since it was saved. The queue leaves a draft alone while its composer
    /// is open, but only knows the composers of its own process: one in the
    /// share sheet can be overtaken by the app.
    ///
    /// Saving or posting the same copy would send again what went out, so
    /// from then on the queue's draft is the post, and this composer has
    /// nothing left to save. One edited since is kept, as a post of its own
    /// under a new id and key, with a word: dropping it would lose what was
    /// written after the failure.
    private func sendQueueTook() async -> QueueOutcome {
        guard let queued = queuedContent, await draftChangedElsewhere(),
            // Asked twice at once, the first answer has settled it.
            queuedContent != nil
        else { return .nothing }
        queuedContent = nil
        waitingContent = nil
        if queued == draftContent {
            hasPosted = true
            return .thisPost
        }
        draftID = UUID()
        idempotencyKey = UUID().uuidString
        hasSavedDraft = false
        savedAt = nil
        previousAttemptMayHaveLanded = false
        DraftSync.shared.noteOpen(draftID, by: self)
        errorMessage = String(
            localized:
                "An earlier version of this post has already gone out. Post again to send this one as well.",
            bundle: .module,
            comment: "Composer: the send queue sent the post before it was edited")
        return .earlierVersion
    }

    /// Saves what is in the composer as it stands, for when the app may get
    /// no other chance: iOS can end an app in the background without a word,
    /// and nothing after that runs. By the composer's own draft id, so the
    /// save made on closing later replaces this one rather than adding a
    /// second.
    ///
    /// Not while a post is on its way: it either lands, and must leave no
    /// draft, or fails, and saves its own.
    public func preserveDraft() async {
        guard !isPosting else { return }
        await saveDraftIfNeeded()
    }

    // MARK: - Posting from another account

    /// Why the post cannot move to another of the person's accounts just now.
    public enum AccountSwitchBlock: Sendable, Equatable {
        /// An edit or a redraft belongs to the post it started from.
        case boundToPost
        /// Uploads went to this account's server, and the other server cannot
        /// use them.
        case media
        /// Something is on its way: the post, an upload, the rest of a thread,
        /// or the post a reopened draft answers.
        case busy
    }

    /// Nil when the post can move to another account. `reuploadable` names
    /// attachments the composer still has the bytes of and can send again
    /// to the other server — what a share brought in.
    public func accountSwitchBlock(reuploadable: Set<String> = []) -> AccountSwitchBlock? {
        if editingStatus != nil || redrafting != nil { return .boundToPost }
        if hasPosted || hasMovedAway || isPosting || isUploading || threadProgress != nil
            || isQueuedForSend
        {
            return .busy
        }
        if (replyTo == nil && restoredReplyToID != nil)
            || (quoting == nil && restoredQuotedID != nil)
        {
            return .busy
        }
        if !attachmentIDs.allSatisfy(reuploadable.contains) { return .media }
        return nil
    }

    /// Why a move to another account did not happen.
    public enum AccountSwitchError: Error, Equatable {
        /// The post this one answers or quotes cannot be found from the
        /// other account's server — a followers-only post, say, or a server
        /// that blocks the other one.
        case contextNotFound
    }

    /// The same post, written as `target`'s account, in a composer of its
    /// own. The post it answers or quotes is looked up through the other
    /// server first: an id is only an id on the server that gave it. What
    /// the person chose comes along; what was only this account's default
    /// becomes the other account's. Uploads do not: the caller sends again
    /// what it can (`accountSwitchBlock`).
    public func moved(to target: AccountSession) async throws -> ComposerModel {
        let reply = try await Self.resolve(replyTo, on: target)
        let quote = try await Self.resolve(quoting, on: target)

        let next = ComposerModel(session: target, replyTo: reply, quoting: quote)
        // Before `prepare()`, which writes a reply's mentions into an empty
        // box only. A handle without a server was this server's person, and
        // must say so on the other one.
        next.text = Self.qualifyingMentions(in: text, from: session, to: target)
        next.threadSegments = threadSegments.map {
            Self.qualifyingMentions(in: $0, from: session, to: target)
        }
        await next.prepare()
        // Again, for whatever was typed while the other server answered —
        // unless the box is empty and `prepare()` has just addressed a reply.
        if !text.isEmpty {
            next.text = Self.qualifyingMentions(in: text, from: session, to: target)
        }
        next.threadSegments = threadSegments.map {
            Self.qualifyingMentions(in: $0, from: session, to: target)
        }

        // Closed over words, the field stays closed, or they would go out.
        next.spoilerText = spoilerText
        next.showsContentWarningField =
            showsContentWarningField
            || (spoilerText.isEmpty && next.showsContentWarningField)
        next.ownSensitive = ownSensitive == true ? true : nil
        if preparedVisibility.map({ $0 != visibility }) ?? true {
            next.visibility = reply?.replyVisibility(default: visibility) ?? visibility
        }
        if preparedLanguage.map({ $0 != language }) ?? true {
            next.language = language
        }
        next.pollOptions = pollOptions
        next.pollMultiple = pollMultiple
        next.pollHideTotals = pollHideTotals
        if hasPoll {
            next.pollExpiresIn = PollRules.closestDuration(to: pollExpiresIn, within: next.limits)
        }
        next.scheduledAt = scheduledAt
        next.quotePolicy = quotePolicy
        next.replyPolicy = replyPolicy
        next.marksAsAIGenerated = marksAsAIGenerated
        next.cardBackgroundID = cardBackgroundID
        next.videoTitle = videoTitle
        // A place the server knows is that server's; a new name is anybody's.
        if case .new = place { next.place = place }
        return next
    }

    /// Lets go of this composer once its post has moved to another account:
    /// the draft it saved here goes, or the old account's Drafts would keep
    /// a copy of a post that is now somebody else's to send.
    public func abandonAfterMove() async {
        hasMovedAway = true
        OpenComposers.forget(self)
        if hasSavedDraft {
            try? await session.supportStore.deleteDraft(id: draftID)
            hasSavedDraft = false
        }
    }

    /// `status` as `target`'s server knows it, looked up by its address.
    static func resolve(_ status: Status?, on target: AccountSession) async throws -> Status? {
        guard let status else { return nil }
        let address = status.displayed.url?.absoluteString ?? status.displayed.uri
        let results: SearchResults
        do {
            results = try await target.client.decode(
                SearchResults.self,
                from: Endpoint.search.search(address, type: "statuses", resolve: true, limit: 1))
        } catch APIError.notFound {
            throw AccountSwitchError.contextNotFound
        }
        guard let found = results.statuses.first else { throw AccountSwitchError.contextNotFound }
        return found
    }

    /// A bare `@name` names somebody on the writer's own server. Moved to an
    /// account elsewhere it would name a stranger there, so it gains the old
    /// server's domain. Handles with a domain, and links, are left alone.
    nonisolated static func qualifyingMentions(
        in text: String, fromDomain: String, toDomain: String
    ) -> String {
        guard !fromDomain.isEmpty, fromDomain.lowercased() != toDomain.lowercased(),
            let expression = try? NSRegularExpression(
                pattern:
                    #"(^|[\s(])@([A-Za-z0-9_][A-Za-z0-9_.\-]*[A-Za-z0-9_]|[A-Za-z0-9_])(?![@\w\-]|\.\w)"#,
                options: .anchorsMatchLines)
        else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return expression.stringByReplacingMatches(
            in: text, range: range,
            withTemplate: "$1@$2@" + NSRegularExpression.escapedTemplate(for: fromDomain))
    }

    private static func qualifyingMentions(
        in text: String, from source: AccountSession, to target: AccountSession
    ) -> String {
        qualifyingMentions(
            in: text, fromDomain: domain(of: source), toDomain: domain(of: target))
    }

    /// The domain in an account's handle, which may differ from the host
    /// its API answers on.
    private static func domain(of session: AccountSession) -> String {
        String(session.snapshot.qualifiedHandle.split(separator: "@").last ?? "")
    }
}
