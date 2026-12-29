// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaIntelligence
import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import PhotosUI
import SwiftUI

#if canImport(ImagePlayground) && !os(tvOS) && !os(watchOS)
    import ImagePlayground
#endif

public struct ComposerView: View {
    @Environment(\.alohaPalette) var palette
    @Environment(AppEnvironment.self) var environment
    @Environment(\.dismiss) private var dismiss
    @Environment(\.composerHost) private var host
    /// In a share extension: the camera, Apple Music and the Mac's file
    /// picker need permissions only the app has (`ComposerHost.isAppExtension`).
    var isInAppExtension: Bool { host?.isAppExtension == true }
    @Environment(\.scenePhase) var scenePhase
    @State private var didSend = false
    @State var showsCardOptions = false
    @State var isShowingPollEditor = false

    @State var model: ComposerModel
    #if os(macOS)
        /// Whether the post is shown as it will read, under the editor.
        @State var isShowingPreview = false
    #endif
    @State var pickedItems: [PhotosPickerItem] = []
    @State var isShowingSchedule = false
    @State var isShowingNextcloudFiles = false
    @State var isShowingPlacePicker = false
    @State var isShowingGIFPicker = false
    @State var isShowingEmojiPicker = false
    /// The same picker chosen from More, so it comes out of More.
    @State var isShowingEmojiPickerFromMore = false
    /// A picture or a video on the pasteboard, which earns paste a place in
    /// a narrow tool row (`ComposerTool.inline`).
    @State var pasteboardHasMedia = false
    #if os(iOS)
        @Environment(\.horizontalSizeClass) var horizontalSizeClass
        @Environment(\.dynamicTypeSize) var dynamicTypeSize
    #endif
    /// What a share handed over, by the attachment it became: the bytes are
    /// still here, so moving the post to another account can send them
    /// again (`switchAccount`).
    @State var handedOver: [String: PrefilledAttachment] = [:]
    @State var isSwitchingAccount = false
    /// Why the last move to another account did not happen.
    @State var accountSwitchError: String?
    @State private var isShowingHeldNotice = false
    @State private var isShowingScheduledNotice = false
    @State private var didPrefill = false
    @State var focusingAttachment: MediaAttachment?
    @State var filteringAttachment: MediaAttachment?
    @State var trimmingVideoAt: URL?
    #if os(macOS)
        /// The Mac's "Attach Files…" open panel.
        @State var isImportingFiles = false
    #endif
    @State var rewritingStyle: RewriteStyle?
    @State var isShowingCamera = false
    @State var isShowingDrafts = false
    @FocusState var isEditorFocused: Bool
    /// Set once the composer has ended on purpose — posted, or cancelled with
    /// the draft saved — so the disappearance that follows is not mistaken
    /// for one that would lose the words.
    @State private var didFinish = false
    /// Asks what Cancel means for a post that is waiting to be sent.
    @State private var isAskingAboutQueue = false
    /// The save waiting for the typing to pause (`scheduleAutosave`).
    @State private var autosave: Task<Void, Never>?
    @State var selection: TextSelection?
    @State var isShowingImagePlayground = false
    /// Why "Share what's playing" inserted nothing, until it is tried again.
    @State var nowPlayingMessage: String?
    #if canImport(ImagePlayground) && !os(tvOS) && !os(watchOS)
        @Environment(\.supportsImagePlayground) var supportsImagePlayground
    #endif
    /// An edit's text as it arrived, so closing an unchanged edit needs no
    /// guard while closing a changed one does.
    private let editBaseline: String?

    private let prefilledText: String
    private let prefilledAttachments: [PrefilledAttachment]

    /// A file handed over by the share extension, uploaded once the composer
    /// appears so the sheet is on screen while it goes up.
    public struct PrefilledAttachment: Sendable, Hashable {
        /// Where the bytes are: in memory, for a picture, or in a file of the
        /// composer's own to delete once it has gone up — a video, which can
        /// be larger than everything a share extension may hold.
        public enum Source: Sendable, Hashable {
            case data(Data)
            case file(URL)
        }

        public var source: Source
        public var filename: String
        public var mimeType: String

        public init(data: Data, filename: String, mimeType: String) {
            self.source = .data(data)
            self.filename = filename
            self.mimeType = mimeType
        }

        public init(fileURL: URL, filename: String, mimeType: String) {
            self.source = .file(fileURL)
            self.filename = filename
            self.mimeType = mimeType
        }
    }

    /// Editing loads the original plain text from `/source`, never the
    /// rendered HTML (docs/07 §8).
    public init(session: AccountSession, editing status: Status, source: StatusSource) {
        self.quoting = nil
        self.prefilledText = ""
        self.prefilledAttachments = []
        self.editBaseline = source.text
        _model = State(
            initialValue: ComposerModel(session: session, editing: status, source: source))
    }

    /// Reopens a saved draft, as it was left.
    public init(session: AccountSession, draft: DraftSnapshot) {
        self.quoting = nil
        self.prefilledText = ""
        self.prefilledAttachments = []
        self.editBaseline = nil
        _model = State(initialValue: ComposerModel(session: session, draft: draft))
    }

    /// Delete & redraft: the post's words from `/source`, in a fresh composer.
    /// The original is deleted only once this one posts.
    public init(session: AccountSession, redrafting status: Status, source: StatusSource) {
        self.quoting = nil
        self.prefilledText = ""
        self.prefilledAttachments = []
        self.editBaseline = nil
        _model = State(
            initialValue: ComposerModel(session: session, redrafting: status, source: source))
    }

    /// The post being quoted, when the composer opened for a quote.
    private let quoting: Status?

    public init(
        session: AccountSession, replyTo: Status? = nil, quoting: Status? = nil,
        prefilledText: String = "", prefilledAttachments: [PrefilledAttachment] = []
    ) {
        self.quoting = quoting
        self.prefilledText = prefilledText
        self.prefilledAttachments = prefilledAttachments
        self.editBaseline = nil
        _model = State(
            initialValue: ComposerModel(session: session, replyTo: replyTo, quoting: quoting))
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.redrafting != nil { redraftNote }
                if let replyTo = model.replyTo { replyContext(replyTo) }
                if let quoting = model.quoting { quoteCard(quoting) }
                if model.showsContentWarningField {
                    contentWarningField
                    ContentWarningPresets(spoilerText: $model.spoilerText)
                }

                #if os(macOS)
                    macHeader
                #else
                    if showsAccountChooser {
                        HStack {
                            accountChooser
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, AlohaMetrics.space4)
                        .padding(.top, AlohaMetrics.space2)
                    }
                #endif

                editor

                #if os(macOS)
                    if isShowingPreview { macPreview }
                #endif

                if !model.pendingGames.isEmpty { gamesHint }
                if model.canBeCard && (showsCardOptions || model.cardBackgroundID != nil) {
                    cardRow
                }

                if let place = model.place { placeChip(place) }
                if model.isNextcloud && model.hasVideoAttachment { videoMetaFields }

                if !model.uploader.progress.items.isEmpty && !model.uploader.progress.isFinished {
                    uploadProgress
                }
                if let message = model.uploader.errorMessage { uploadError(message) }
                if let message = model.errorMessage { uploadError(message) }
                if model.isQueuedForSend, !model.isPosting { waitingNote }
                if let message = nowPlayingMessage { uploadError(message) }
                if let message = accountSwitchError { uploadError(message) }
                if let scheduledAt = model.scheduledAt { scheduleBanner(scheduledAt) }
                if !model.attachments.isEmpty { mediaStrip }
                if !model.threadSegments.isEmpty { threadEditor }
                if model.hasPoll {
                    Button {
                        isShowingPollEditor = true
                    } label: {
                        Label {
                            Text("Edit poll", bundle: .module, comment: "Composer action")
                        } icon: {
                            // Post is greyed out by a poll the server would
                            // refuse; this says where to look.
                            Image(
                                systemName: model.pollProblem == nil
                                    ? AlohaSymbol.poll : AlohaSymbol.warning)
                        }
                    }
                    .buttonStyle(.bordered)
                    .padding(AlohaMetrics.space2)
                    .disabled(!model.canEditPoll)
                }
                pollEditNotes

                toolbar
                if host?.showsInlineActions == true { inlineActions }
            }
            .background(palette.background)
            .sensoryFeedback(.success, trigger: didSend)
            #if !os(tvOS) && !os(watchOS)
                // A picture or a video dragged in from Photos, Files or
                // another app is an attachment, the same as one picked.
                .dropDestination(for: DroppedMedia.self) { items, _ in
                    guard model.canAddMedia, !items.isEmpty else { return false }
                    Task { await attach(items) }
                    return true
                }
            #endif
            #if os(macOS)
                .modifier(
                    MacMediaPaste(isImporting: $isImportingFiles, canAttach: model.canAddMedia) {
                        pasted in
                        switch pasted {
                        case .files(let urls): Task { await attachFiles(urls) }
                        case .image(let data):
                            Task { await attach([.image(DroppedImage(data: data))]) }
                        }
                    })
            #endif
            .navigationTitle(model.title)
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if host?.showsInlineActions != true {
                    ToolbarItem(placement: .cancellationAction) { cancelButton }
                    ToolbarItem(placement: .confirmationAction) { postButton }
                        #if os(iOS) || os(macOS)
                            .sharedBackgroundVisibility(.hidden)
                        #endif
                }
            }
            .alert(
                Text(
                    "Some media has no description", bundle: .module,
                    comment: "Alt text warning title"),
                isPresented: $model.isShowingAltTextWarning
            ) {
                altTextCoachActions
            } message: {
                // It warns once; it never blocks (docs/07 §4). Waiting
                // suggestions are the exception to "once", and say why.
                if model.attachmentsAwaitingReview.isEmpty {
                    Text(
                        "Descriptions let people using a screen reader know what you posted. You can switch this reminder off in Settings.",
                        bundle: .module, comment: "Alt text warning detail")
                } else {
                    Text(
                        "Suggested descriptions are added only once you accept them. Check each one says what matters in the photo.",
                        bundle: .module,
                        comment: "Alt text warning detail when suggestions wait for review")
                }
            }
            .photosPicker(
                isPresented: $model.isShowingMediaPicker,
                selection: $pickedItems,
                maxSelectionCount: model.limits.maxMediaAttachments,
                matching: .any(of: [.images, .videos])
            )
            .onChange(of: pickedItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await model.uploader.whileFetching { await ingest(items) } }
            }
            .sheet(isPresented: $isShowingPollEditor) {
                NavigationStack {
                    ScrollView { pollEditor }
                        .navigationTitle(
                            Text("Poll", bundle: .module, comment: "Poll editor title")
                        )
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button {
                                    isShowingPollEditor = false
                                } label: {
                                    Text("Done", bundle: .module, comment: "Sheet action")
                                }
                            }
                            ToolbarItem(placement: .cancellationAction) {
                                Button(role: .destructive) {
                                    // The composer says what that means for
                                    // the votes of a poll already out.
                                    model.pollOptions = []
                                    isShowingPollEditor = false
                                } label: {
                                    Text(
                                        "Remove poll", bundle: .module,
                                        comment: "Poll editor action")
                                }
                            }
                        }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $isShowingDrafts) {
                NavigationStack {
                    DraftsView(
                        session: model.session, excluding: model.draftSnapshot.id
                    ) { draft in
                        Task { await open(draft) }
                    }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button {
                                isShowingDrafts = false
                            } label: {
                                Text("Cancel", bundle: .module, comment: "Sheet action")
                            }
                        }
                    }
                }
            }
            .sheet(item: $filteringAttachment) { attachment in
                PhotoFilterSheet(attachment: attachment, uploader: model.uploader)
            }
            .sheet(item: $focusingAttachment) { attachment in
                FocalPointEditor(
                    attachment: attachment, initial: model.focalPoints[attachment.id]
                ) { point in
                    Task { await model.setFocalPoint(point, for: attachment) }
                }
            }
            // A held post is not a failure: it is published once somebody has
            // looked at it, and the person should hear that rather than watch
            // it vanish (the server's own rule for its review queue).
            .alert(
                Text("Waiting for review", bundle: .module, comment: "Held for review title"),
                isPresented: $isShowingHeldNotice
            ) {
                Button {
                    finish(.posted)
                } label: {
                    Text("OK", bundle: .module, comment: "Held for review action")
                }
            } message: {
                Text(
                    "Your post is with a moderator and will appear once it has been looked at. Until then it is on your profile, under Drafts.",
                    bundle: .module, comment: "Held for review detail")
            }
            // A scheduled post is a success with nothing to show for it yet,
            // so the composer says when it will go out and where to find it
            // rather than vanishing as if the post were already up.
            .alert(
                Text("Scheduled", bundle: .module, comment: "Scheduled post confirmation title"),
                isPresented: $isShowingScheduledNotice
            ) {
                Button {
                    finish(.posted)
                } label: {
                    Text("OK", bundle: .module, comment: "Scheduled post confirmation action")
                }
            } message: {
                if let date = model.scheduledFor {
                    Text(
                        """
                        Your post will go out on \
                        \(date.formatted(.dateTime.weekday().day().month().hour().minute())). \
                        You can change or cancel it on your profile, under Drafts.
                        """,
                        bundle: .module,
                        comment: "Scheduled post confirmation. The argument is a date and time.")
                }
            }
            .sheet(isPresented: $isShowingNextcloudFiles) {
                if let credentials = nextcloudCredentials {
                    NextcloudFileBrowser(
                        credentials: credentials,
                        acceptedTypes: model.limits.supportedMIMETypes,
                        limits: model.limits
                    ) { file in
                        Task {
                            await model.uploader.addFromNextcloudFiles(
                                path: file.path, description: nil)
                        }
                    }
                } else {
                    // No Nextcloud connection: a path still works, because the
                    // server resolves it. Browsing is what needs credentials.
                    NextcloudFilePicker { path in
                        Task {
                            await model.uploader.addFromNextcloudFiles(
                                path: path, description: nil)
                        }
                    }
                }
            }
            .sheet(
                item: Binding(
                    get: { trimmingVideoAt.map { TrimRequest(url: $0) } },
                    set: { trimmingVideoAt = $0?.url })
            ) { request in
                VideoTrimView(url: request.url, limits: model.limits) { prepared in
                    Task { await model.uploader.add(prepared: prepared) }
                }
            }
            // A rewrite is proposed beside what was written, never applied in
            // place: the words are the person's until they choose otherwise
            // (docs/10 §3).
            .sheet(item: $rewritingStyle) { style in
                RewriteSheet(
                    original: model.text, style: style,
                    maximumCharacters: model.limits.maxStatusCharacters,
                    intelligence: environment.intelligence
                ) { proposal in
                    model.text = proposal
                }
            }
            #if os(iOS)
                .fullScreenCover(isPresented: $isShowingCamera) {
                    CameraCapture { captured in
                        switch captured {
                        case .photo(let data, let mimeType):
                            let ext = mimeType == "image/heic" ? "heic" : "jpg"
                            Task {
                                await model.uploader.add(
                                    data: data, filename: "camera-\(UUID().uuidString).\(ext)",
                                    mimeType: mimeType)
                            }
                        case .movie(let url):
                            // The same trim sheet a picked video goes through.
                            trimmingVideoAt = url
                        }
                    }
                    .ignoresSafeArea()
                }
            #endif
            .sheet(
                item: $model.isShowingAltTextFor,
                onDismiss: { model.altTextEditorDidClose() }
            ) { attachment in
                AltTextEditor(
                    attachment: attachment,
                    suggestion: model.altTextSuggestions[attachment.id],
                    onSave: { model.saveDescription($0, for: attachment.id) },
                    onDiscardSuggestion: { model.discardSuggestion(for: attachment.id) },
                    onSuggest: { model.suggest($0, for: attachment.id) })
            }
            .task {
                // Once, though the task runs again whenever the composer
                // comes back on screen.
                let isFirstRun = !didPrefill
                didPrefill = true
                // Before `prepare()` waits on the network, and only into an
                // empty box, so nothing typed meanwhile is written over.
                if isFirstRun, !prefilledText.isEmpty, model.text.isEmpty {
                    model.text = prefilledText
                }
                guard isFirstRun, !prefilledAttachments.isEmpty else {
                    await model.prepare()
                    return
                }
                // The hand-over files stay until the share ends — its host
                // removes them (`SharePayload.removeFiles`) — so a move to
                // another account can send them again.
                //
                // One stretch of uploading from here to the last file: Post
                // pressed before the first, or between two, would go out
                // without the rest.
                let model = model
                await model.uploader.whileFetching {
                    await model.prepare()
                    for attachment in prefilledAttachments {
                        if let id = await Self.upload(attachment, with: model.uploader) {
                            handedOver[id] = attachment
                        }
                    }
                }
            }
            .onAppear { isEditorFocused = true }
            // Handoff carries a new post's text to the other device. A reply,
            // a quote or an edit is not offered: the post it belongs to does
            // not travel with it, and without it the text would land as a new
            // top-level post.
            .userActivity(
                Continuity.composing,
                isActive: model.replyTo == nil && model.quoting == nil
                    && model.editingStatus == nil && !model.text.isEmpty
            ) { activity in
                Continuity.configureComposing(
                    activity, draft: model.text, account: AccountIdentity(session: model.session))
            }
        }
        .interactiveDismissDisabled(dismissal.isGuarded && !didFinish)
        .modifier(
            QueueChoiceAlert(isPresented: $isAskingAboutQueue) {
                closeComposer()
            } keepAsDraft: {
                model.keepAsDraft()
                closeComposer()
            }
        )
        // iOS can end an app it has put in the background without another
        // word, and then `onDisappear` never comes. What was written is saved
        // on the way out instead — already at inactive, which leaves time for
        // the store to write, and with the system asked for the time to
        // finish — and closing normally later replaces that save.
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active, !didFinish else { return }
            let model = model
            ExpiringActivity.run("Saving the draft") { await model.preserveDraft() }
        }
        .onChange(of: model.draftContent) { before, after in
            // Another id is another draft put in the composer, not an edit:
            // it is saved already, as it was left.
            guard before.id == after.id else { return }
            scheduleAutosave()
        }
        // Edited after it failed to go out: what the store has on the send
        // queue is not the post any more, and does not wait for a pause in
        // the typing to come off it.
        .onChange(of: model.isQueuedForSend) { wasQueued, isQueued in
            guard wasQueued, !isQueued, !didFinish else { return }
            let model = model
            Task { await model.preserveDraft() }
        }
        // Every way out that is not Post or Cancel — the shell replacing the
        // sheet, the account changing underneath it, a window closing — still
        // keeps what was written.
        .onDisappear {
            autosave?.cancel()
            // Under the camera's full-screen cover the composer is still
            // open, and its draft not the send queue's to take.
            let isCovered = isShowingCamera
            if !isCovered { OpenComposers.forget(model) }
            guard !didFinish else { return }
            UploadActivityController.shared.cancel()
            let model = model
            Task {
                await model.saveDraftIfNeeded()
                if !isCovered { await sendIfWaiting(model) }
                await model.saveDraftWhenUploadsSettle()
            }
        }
    }

    /// How long the typing has to pause before what was written is saved.
    static let autosaveDelay = Duration.seconds(2)

    /// Saves the draft a moment after the last change, so that what was
    /// written survives a crash, the process being ended, or a quit that
    /// does not wait for the save on closing. By the composer's own draft
    /// id, so each save replaces the last rather than adding a draft, and
    /// none once the post is out (`ComposerModel.preserveDraft`).
    private func scheduleAutosave() {
        autosave?.cancel()
        guard !didFinish else { return }
        let model = model
        autosave = Task {
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled, !didFinish else { return }
            await model.preserveDraft()
        }
    }

    /// Whether this composer may switch to a saved draft. Not while editing
    /// a post, which is not a draft and would be lost, nor for a redraft,
    /// whose original is deleted only when it posts; nor in a share
    /// extension, which is there to post what was shared.
    var canOpenDrafts: Bool {
        host == nil && model.editingStatus == nil && model.redrafting == nil
    }

    /// Puts a saved draft in this composer. What was being written is saved
    /// as a draft of its own first — under its own id, so it is in Drafts
    /// to come back to — and an upload still going up joins it when it
    /// lands, as it would had the composer been closed.
    private func open(_ draft: DraftSnapshot) async {
        isShowingDrafts = false
        let previous = model
        autosave?.cancel()
        OpenComposers.forget(previous)
        await previous.saveDraftIfNeeded()
        let next = ComposerModel(session: previous.session, draft: draft)
        // A selection is a range in the old text, meaningless in the new.
        selection = nil
        model = next
        Task {
            await sendIfWaiting(previous)
            await previous.saveDraftWhenUploadsSettle()
        }
        await next.prepare()
    }

    private var dismissal: ComposerDismissal {
        ComposerDismissal(
            text: model.text, spoilerText: model.ownSpoilerText,
            hasAttachments: !model.attachments.isEmpty, hasPoll: model.hasPoll,
            threadSegments: model.threadSegments, editBaseline: editBaseline,
            hasOtherEdits: model.hasEdits)
    }

    /// "Send when online" or "Keep as draft", for Cancel on a post that is
    /// waiting to be sent.
    private struct QueueChoiceAlert: ViewModifier {
        @Binding var isPresented: Bool
        let send: () -> Void
        let keepAsDraft: () -> Void

        func body(content: Content) -> some View {
            content.alert(
                Text(
                    "This post hasn't been sent yet", bundle: .module,
                    comment: "Title when closing the composer on a post waiting for a network"),
                isPresented: $isPresented
            ) {
                Button(action: send) {
                    Text(
                        "Send when online", bundle: .module,
                        comment: "Close the composer; the post goes out by itself later")
                }
                Button(action: keepAsDraft) {
                    Text(
                        "Keep as draft", bundle: .module,
                        comment: "Close the composer; the post stays in Drafts, unsent")
                }
                Button(role: .cancel) {
                } label: {
                    Text(
                        "Continue editing", bundle: .module,
                        comment: "Return to the composer without closing it")
                }
            }
        }
    }

    // MARK: - Posting

    /// The coach's choices: write one, have this device draft them where it
    /// can (docs/10 §4), or post as it is — always one tap away.
    @ViewBuilder
    private var altTextCoachActions: some View {
        if !model.attachmentsAwaitingReview.isEmpty {
            Button {
                model.reviewSuggestions()
            } label: {
                Text("Review suggestions", bundle: .module, comment: "Alt text warning action")
            }
        } else if let attachment = model.firstUndescribedAttachment {
            Button {
                model.editDescription(of: attachment)
            } label: {
                Text("Add a description", bundle: .module, comment: "Alt text warning action")
            }
        }
        // Suggestions, not descriptions: nothing is sent from here. What the
        // device writes waits on each image for the person to accept, edit
        // or discard, and until then the image still counts as undescribed
        // — so Post asks again rather than posting it unread (docs/10 §4).
        if model.imagesAwaitingDescription > 0,
            environment.intelligence.availability.isAvailable
        {
            Button {
                Task { await model.describeAllImages(environment: environment) }
            } label: {
                Text("Describe on this device", bundle: .module, comment: "Alt text warning action")
            }
        }
        Button {
            Task { await send(skippingAltTextCheck: true) }
        } label: {
            Text("Post anyway", bundle: .module, comment: "Alt text warning action")
        }
        Button(role: .cancel) {
        } label: {
            Text("Not now", bundle: .module, comment: "Alt text warning action")
        }
    }

    private func send(skippingAltTextCheck: Bool = false) async {
        let model = model
        guard await model.post(skippingAltTextCheck: skippingAltTextCheck) else {
            // Closed while the post was on its way, and it failed: it waits
            // on the queue now, which passed it over until here.
            if didFinish { await sendIfWaiting(model) }
            return
        }
        if model.wasHeldForReview {
            isShowingHeldNotice = true
        } else if model.scheduledFor != nil {
            didSend.toggle()
            isShowingScheduledNotice = true
        } else {
            didSend.toggle()
            finish(.posted)
        }
    }

    /// Done, one way or the other: the host's own ending where there is one
    /// (a share extension), otherwise the sheet's.
    private func finish(_ outcome: ComposerOutcome) {
        didFinish = true
        autosave?.cancel()
        OpenComposers.forget(model)
        if let host {
            host.finish(outcome)
        } else {
            dismiss()
        }
    }

    // MARK: - Actions

    private var cancelButton: some View {
        Button {
            close()
        } label: {
            Text("Cancel", bundle: .module, comment: "Composer action")
                .foregroundStyle(palette.label)
        }
        .keyboardShortcut(.cancelAction)
    }

    private var postButton: some View {
        Button {
            Task { await send() }
        } label: {
            if model.isPosting {
                ProgressView()
            } else {
                Text("Post", bundle: .module, comment: "Composer action")
                    .font(.subheadline.weight(.semibold))
            }
        }
        // Not `.borderedProminent`: its translucent fill fails the contrast
        // audit over some themes — `alohaProminent` paints the accent itself.
        .buttonStyle(.alohaProminentCompact)
        .disabled(!model.canPost)
        .keyboardShortcut(.return, modifiers: .command)
    }

    /// Cancel and Post under the composer, for a host whose toolbar is not
    /// the composer's to fill (`ComposerHost.showsInlineActions`).
    private var inlineActions: some View {
        HStack {
            cancelButton
            Spacer()
            postButton
        }
        .padding(.horizontal, AlohaMetrics.space4)
        .padding(.vertical, AlohaMetrics.space3)
    }

    /// The composer's own account's, not the active one's: a reply written
    /// as another account browses that account's Files, whose paths are the
    /// ones its server can copy from.
    private var nextcloudCredentials: NextcloudLoginFlow.Credentials? {
        (try? environment.credentials.nextcloudCredentials(for: model.session.id)) ?? nil
    }

    /// Cancel. A post that is waiting to be sent has been posted as far as
    /// the person is concerned, so whether it still goes out is theirs to
    /// say; closing used to take it off the queue without a word.
    private func close() {
        if model.isQueuedForSend, !model.isPosting {
            isAskingAboutQueue = true
        } else {
            closeComposer()
        }
    }

    /// Has the send queue try a post this composer leaves waiting: the
    /// network may be back already, and then nothing else would. Not from a
    /// share extension, which can end at any moment; the app sends it.
    private func sendIfWaiting(_ model: ComposerModel) async {
        guard model.isQueuedForSend, !isInAppExtension else { return }
        await environment.sendQueue.drainAll()
    }

    private func closeComposer() {
        // Nothing is in progress once the composer is closed unposted, so an
        // upload's Live Activity does not linger on the Lock Screen.
        UploadActivityController.shared.cancel()
        let model = model
        Task {
            await model.saveDraftIfNeeded()
            finish(.cancelled)
            await sendIfWaiting(model)
            // A file still going up is not dropped: it joins the draft once
            // it lands. (A share extension ends with the composer, and its
            // upload with it.)
            await model.saveDraftWhenUploadsSettle()
        }
    }
}
