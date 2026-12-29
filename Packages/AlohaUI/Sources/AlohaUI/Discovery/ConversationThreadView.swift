// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaHTML
import AlohaModels
import AlohaNetwork
import SwiftUI

/// One direct-message thread as a chat: the other person in the bar, day
/// separators, bubbles that sit right for yours and left for theirs, and a
/// message field at the foot with visibility locked to direct (docs/05 §8).
///
/// The shape follows Nextcloud Social's Messages page: consecutive messages
/// from one sender group under a single avatar, and a bubble's corner nearest
/// the sender is the sharp one.
public struct ConversationThreadView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.openURL) private var openURL

    private let conversation: Conversation
    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void
    private let externalDraft: Binding<String>?
    private let externalSendKey: Binding<RetryKey>?

    @State private var messages: [Status] = []
    @State private var loadID = UUID()
    @State private var updatedMessageIDs = Set<String>()
    @State private var draft = ""
    @State private var isLoading = true
    @State private var isSending = false
    @State private var errorMessage: String?
    /// A message that did not go out is a different problem from a thread
    /// that did not load, and it belongs next to the field that still holds
    /// the text.
    @State private var sendError: String?
    /// The key of the message being sent, the same for every try of it.
    @State private var localSendKey = RetryKey()
    /// The warning the next message goes out behind, while its field shows.
    @State private var warning = ""
    @State private var showsWarningField: Bool
    /// Messages whose content warning was opened, by id.
    @State private var revealed: Set<String> = []
    @FocusState private var isFieldFocused: Bool
    /// The account's Nextcloud Talk, when it can start calls: what puts
    /// "Start a call" in the bar (docs/14 §7).
    @State private var talk: NextcloudTalk.Capabilities?
    @State private var isConfirmingCall = false
    @State private var isStartingCall = false

    public init(
        conversation: Conversation, session: AccountSession,
        onAction: @escaping (StatusRowAction) -> Void,
        draft: Binding<String>? = nil
    ) {
        self.init(
            conversation: conversation, session: session, onAction: onAction, draft: draft,
            sendKey: nil)
    }

    /// The same screen with the retry key held by its owner, so the key
    /// survives the view being rebuilt when another conversation is selected.
    init(
        conversation: Conversation, session: AccountSession,
        onAction: @escaping (StatusRowAction) -> Void,
        draft: Binding<String>?,
        sendKey: Binding<RetryKey>?
    ) {
        self.conversation = conversation
        self.session = session
        self.onAction = onAction
        externalDraft = draft
        externalSendKey = sendKey
        _showsWarningField = State(
            initialValue: session.settings.alwaysShowContentWarningField)
    }

    /// The reply text. On a split view the shell owns it so leaving the row
    /// and coming back finds the unsent message; elsewhere it is local.
    private var draftBinding: Binding<String> { externalDraft ?? $draft }
    private var draftText: String { draftBinding.wrappedValue }

    /// On a split view the shell owns the key as well, so switching away and
    /// back keeps the same idempotency key for the same unsent words.
    private var sendKeyBinding: Binding<RetryKey> { externalSendKey ?? $localSendKey }

    /// The people in the thread other than you.
    private var others: [Account] {
        conversation.accounts.filter { $0.id != session.snapshot.serverAccountID }
    }

    private var title: String {
        let names = others.map(\.bestDisplayName)
        return names.isEmpty
            ? String(localized: "You", bundle: .module, comment: "Conversation with nobody else")
            : names.formatted(.list(type: .and))
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if isLoading && messages.isEmpty {
                        ProgressView().padding(.top, AlohaMetrics.space6)
                    }

                    if messages.isEmpty && !isLoading { intro }

                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if startsNewDay(at: index) {
                            daySeparator(message.createdAt)
                        }
                        bubbleRow(message, at: index)
                            .id(message.id)
                    }

                    // An anchor under the last bubble, so scrolling to the
                    // bottom lands past its timestamp rather than on it.
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, AlohaMetrics.space3)
                .padding(.vertical, AlohaMetrics.space2)
            }
            // Unavailable on visionOS, where there is no keyboard over the
            // content to dismiss.
            #if !os(visionOS)
                .scrollDismissesKeyboard(.interactively)
            #endif
            .onChange(of: messages.last?.id) { _, _ in
                scrollToBottom(proxy)
            }
            // The warning's field takes room from the newest message — but
            // only once it has opened: scrolled to before, it is covered.
            .onChange(of: showsWarningField) { _, isShown in
                guard isShown else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(250))
                    scrollToBottom(proxy)
                }
            }
            .task {
                await load()
                scrollToBottom(proxy, animated: false)
            }
        }
        .onStatusUpdated(for: session) { updated in
            let existingIndex = messages.firstIndex { $0.displayed.id == updated.id }
            let isDirectReply = ConversationThreadLoadMerge.acceptsDirectReply(
                updated, to: messages)
            guard existingIndex != nil || isDirectReply else { return }
            updatedMessageIDs.insert(updated.id)
            if let existingIndex {
                messages[existingIndex] = messages[existingIndex].following(updated)
            }
            if isDirectReply {
                merge([updated])
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let sendError {
                    failureStrip(sendError, retry: .send)
                } else if let errorMessage {
                    failureStrip(errorMessage, retry: .load)
                }
                composer
            }
        }
        // After the inset, so the field sits on the palette rather than on
        // whatever is behind the window — glass needs that to blur.
        .background(palette.background)
        #if !os(macOS)
            .navigationTitle(Text(title))
        #endif
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .principal) { header }
                #if os(macOS)
                    .sharedBackgroundVisibility(.hidden)
                #endif
            if talk != nil, !others.isEmpty {
                ToolbarItem(placement: .primaryAction) { callButton }
            }
        }
        .alohaRefreshable { await load() }
        .task(id: session.hasNextcloudConnection) {
            talk = await TalkCall.capabilities(for: session, environment: environment)
        }
        .alert(
            Text("Start a call?", bundle: .module, comment: "Talk call confirmation title"),
            isPresented: $isConfirmingCall
        ) {
            Button {
                Task { await startCall() }
            } label: {
                Text("Start call", bundle: .module, comment: "Talk call confirmation action")
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", bundle: .module, comment: "Talk call confirmation cancel")
            }
        } message: {
            Text(
                "A Nextcloud Talk call named “\(callName)” is made on your Nextcloud and its link is posted here. Anyone with the link can join, including people on other servers.",
                bundle: .module,
                comment:
                    "Talk call confirmation. The argument is the call's name, made of the participants' names."
            )
        }
    }

    // MARK: - Calls

    private var callName: String {
        TalkCall.roomName(
            others: others.map(\.bestDisplayName), you: session.snapshot.bestDisplayName)
    }

    private var callButton: some View {
        Button {
            isConfirmingCall = true
        } label: {
            if isStartingCall {
                ProgressView()
            } else {
                Label {
                    Text(
                        "Start a call", bundle: .module,
                        comment: "Conversation action: start a Nextcloud Talk call")
                } icon: {
                    Image(systemName: "video")
                }
            }
        }
        .disabled(isStartingCall || isSending)
        .help(
            Text(
                "Start a call", bundle: .module,
                comment: "Conversation action: start a Nextcloud Talk call"))
    }

    /// Makes the room, posts its link here so everybody in the conversation
    /// can join, then opens it. The link goes out before the call opens: a
    /// call nobody else knows about is one the person sits in alone.
    private func startCall() async {
        guard let talk, !isStartingCall else { return }
        isStartingCall = true
        defer { isStartingCall = false }
        do {
            let call = try await TalkCall.start(
                named: callName, capabilities: talk, session: session, environment: environment)
            let text = String(
                localized: "Join the call on Nextcloud Talk: \(call.joinURL.absoluteString)",
                bundle: .module,
                comment:
                    "Message posted into a conversation when a call starts. The argument is the call's link."
            )
            do {
                try await post(text, idempotencyKey: UUID().uuidString)
                sendError = nil
            } catch {
                await session.handle(error)
                sendError = String(
                    localized:
                        "The call was made, but its link couldn't be posted here. It opens now; share the link from Talk.",
                    bundle: .module, comment: "Talk call link could not be posted")
            }
            await TalkCall.open(call, with: openURL)
        } catch NextcloudTalk.TalkError.unauthorised {
            sendError = String(
                localized: "Your Nextcloud connection has expired. Reconnect it in Settings.",
                bundle: .module, comment: "WebDAV auth failure")
        } catch {
            sendError = String(
                localized: "The call couldn't be started on your Nextcloud.",
                bundle: .module, comment: "Talk call creation failure")
        }
    }

    // MARK: - Header

    private var header: some View {
        Button {
            if let first = others.first { onAction(.openProfile(first)) }
        } label: {
            HStack(spacing: AlohaMetrics.space2) {
                ConversationAvatar(accounts: others, size: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.label)
                        .lineLimit(1)
                    Label {
                        Text(
                            "Private conversation", bundle: .module,
                            comment: "Conversation header subtitle"
                        )
                    } icon: {
                        Image(systemName: "lock.fill")
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.caption2)
                    .lineLimit(1)
                    .foregroundStyle(palette.secondaryLabel)
                }
            }
        }
        .buttonStyle(.plain)
        #if os(macOS)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .alohaGlassEffect(.regular.interactive(), in: Capsule())
        #endif
        // With nobody else in the thread there is no profile to open, and a
        // control that does nothing is worse than no control at all.
        .disabled(others.isEmpty)
        .accessibilityLabel(
            Text(
                "Private conversation with \(title)", bundle: .module,
                comment: "Conversation header label"))
    }

    private var intro: some View {
        VStack(spacing: AlohaMetrics.space2) {
            ConversationAvatar(accounts: others, size: 72)
            Text(title)
                .font(AlohaType.display)
            if let first = others.first {
                Text(first.qualifiedHandle(localHost: session.snapshot.instanceHost))
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.tertiaryLabel)
            }
            Text(
                "Only the people in this conversation can see what you write here.",
                bundle: .module, comment: "Conversation intro"
            )
            .font(.footnote)
            .foregroundStyle(palette.secondaryLabel)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AlohaMetrics.space6)
    }

    // MARK: - Messages

    private func isOwn(_ message: Status) -> Bool {
        message.account.id == session.snapshot.serverAccountID
    }

    private func startsNewDay(at index: Int) -> Bool {
        guard index > 0 else { return true }
        return !Calendar.current.isDate(
            messages[index - 1].createdAt, inSameDayAs: messages[index].createdAt)
    }

    /// True when the message after this one is from the same sender on the
    /// same day, so the avatar and timestamp wait for the group's end.
    private func continuesGroup(at index: Int) -> Bool {
        guard index + 1 < messages.count else { return false }
        let next = messages[index + 1]
        return next.account.id == messages[index].account.id
            && Calendar.current.isDate(next.createdAt, inSameDayAs: messages[index].createdAt)
            && next.createdAt.timeIntervalSince(messages[index].createdAt) < 5 * 60
    }

    private func daySeparator(_ date: Date) -> some View {
        Text(dayLabel(date))
            .font(AlohaType.micro)
            .foregroundStyle(palette.secondaryLabel)
            .padding(.horizontal, AlohaMetrics.space3)
            .padding(.vertical, AlohaMetrics.space1)
            .background(palette.surfaceRaised, in: Capsule())
            .padding(.vertical, AlohaMetrics.space3)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }

    private func dayLabel(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return String(
                localized: "Today", bundle: .module, comment: "Conversation day separator")
        }
        if calendar.isDateInYesterday(date) {
            return String(
                localized: "Yesterday", bundle: .module, comment: "Conversation day separator")
        }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func bubbleRow(_ message: Status, at index: Int) -> some View {
        let own = isOwn(message)
        let isLast = !continuesGroup(at: index)
        return HStack(alignment: .bottom, spacing: AlohaMetrics.space2) {
            if own {
                Spacer(minLength: 48)
            } else {
                // The avatar sits under the last bubble of a run; the ones
                // above leave its column empty so the bubbles line up.
                Group {
                    if isLast {
                        Button {
                            onAction(.openProfile(message.account))
                        } label: {
                            AvatarView(account: message.account, size: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 28, height: 28)
            }

            VStack(alignment: own ? .trailing : .leading, spacing: 3) {
                bubble(message, own: own)
                if isLast {
                    Text(message.createdAt, format: .dateTime.hour().minute())
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryLabel)
                        .padding(.horizontal, AlohaMetrics.space1)
                }
            }

            if !own { Spacer(minLength: 48) }
        }
        .padding(.bottom, isLast ? AlohaMetrics.space2 : 0)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel(message, own: own))
    }

    private func bubble(_ message: Status, own: Bool) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            if message.hasContentWarning { spoilerRow(message) }
            if showsBody(message) { bubbleBody(message) }
        }
        .font(.body)
        .foregroundStyle(own ? palette.onAccent : palette.label)
        // Links and mentions are drawn in the accent, which vanishes on an
        // accent bubble; your own bubbles get a palette that keeps them legible.
        .environment(\.alohaPalette, own ? ownBubblePalette : palette)
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.vertical, AlohaMetrics.space2)
        .background(own ? palette.accent : palette.surfaceRaised, in: BubbleShape(own: own))
        .contextMenu {
            Button {
                onAction(.reply(message))
            } label: {
                Label {
                    Text("Reply", bundle: .module, comment: "Status action")
                } icon: {
                    Image(systemName: AlohaSymbol.reply)
                }
            }
            Button {
                onAction(.open(message))
            } label: {
                Label {
                    Text("Open post", bundle: .module, comment: "Conversation bubble action")
                } icon: {
                    Image(systemName: "arrow.up.right.square")
                }
            }
            Divider()
            StatusMenu(status: message, onAction: onAction)
        }
    }

    @ViewBuilder
    private func bubbleBody(_ message: Status) -> some View {
        if !plainText(message).isEmpty {
            RichTextView(status: message, isSelectable: true) { link in
                onAction(.followLink(link))
            }
        }

        if !message.mediaAttachments.isEmpty {
            MediaGrid(
                attachments: message.mediaAttachments,
                isSensitive: message.sensitive,
                policy: session.settings.sensitiveMediaPolicy
            ) { index in
                onAction(.openMedia(status: message, index: index))
            }
            .frame(maxWidth: 260)
        }

        if let poll = message.poll {
            PollView(poll: poll) { choices in
                onAction(.vote(message, choices: choices))
            }
        }
    }

    /// What is behind a content warning stays there until it is opened, as
    /// it does in a timeline.
    private func showsBody(_ message: Status) -> Bool {
        !message.hasContentWarning || revealed.contains(message.id)
    }

    /// The warning, which opens and closes what is behind it.
    private func spoilerRow(_ message: Status) -> some View {
        let isRevealed = revealed.contains(message.id)
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                if isRevealed {
                    revealed.remove(message.id)
                } else {
                    revealed.insert(message.id)
                }
            }
            RevealedContent.shared.setSpoiler(message.id, revealed: !isRevealed)
        } label: {
            HStack(spacing: AlohaMetrics.space2) {
                Image(systemName: AlohaSymbol.warning)
                Text(message.spoilerText)
                    .multilineTextAlignment(.leading)
                Image(systemName: isRevealed ? "chevron.up" : "chevron.down")
            }
            .font(.footnote.weight(.medium))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var ownBubblePalette: AlohaPalette {
        var inverted = palette
        inverted.label = palette.onAccent
        inverted.secondaryLabel = palette.onAccent.opacity(0.85)
        inverted.tertiaryLabel = palette.onAccent.opacity(0.7)
        inverted.mention = palette.onAccent
        inverted.hashtag = palette.onAccent
        inverted.accent = palette.onAccent
        inverted.surfaceRaised = palette.onAccent.opacity(0.2)
        return inverted
    }

    private func accessibilityLabel(_ message: Status, own: Bool) -> Text {
        let who =
            own
            ? String(localized: "You", bundle: .module, comment: "Conversation own message sender")
            : message.account.bestDisplayName
        let when = message.createdAt.formatted(.dateTime.hour().minute())
        var parts = [who, when]
        if message.hasContentWarning { parts.append(message.spoilerText) }
        // Read out only once opened, as it is only shown then.
        guard showsBody(message) else { return Text(verbatim: parts.joined(separator: ", ")) }
        let body = plainText(message)
        if !body.isEmpty { parts.append(body) }
        if !message.mediaAttachments.isEmpty {
            parts.append(
                String(
                    AttributedString(
                        localized: "^[\(message.mediaAttachments.count) attachment](inflect: true)",
                        bundle: .module, comment: "Accessibility media count"
                    ).characters))
        }
        return Text(verbatim: parts.joined(separator: ", "))
    }

    // MARK: - Composer

    /// Which of the two things that can fail is being reported, so the
    /// retry runs that one.
    private enum Retry { case load, send }

    /// The failure sits above the field, not at the head of a scroll that
    /// has already moved on to the newest message.
    private func failureStrip(_ message: String, retry: Retry) -> some View {
        let title: String
        switch retry {
        case .load:
            title = String(localized: "Couldn't load this conversation", bundle: .module)
        case .send:
            title = String(localized: "Message not sent", bundle: .module)
        }
        return AlohaErrorStrip(
            message: message, title: title,
            retry: { Task { await perform(retry) } }
        )
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.vertical, AlohaMetrics.space1)
    }

    private func perform(_ retry: Retry) async {
        switch retry {
        case .load: await load()
        case .send: await send()
        }
    }

    private var composer: some View {
        VStack(spacing: 0) {
            if showsWarningField { warningField }
            messageBar
        }
    }

    /// The composer's own warning field and presets, above the message.
    private var warningField: some View {
        VStack(spacing: 0) {
            TextField(
                text: $warning,
                prompt: Text(
                    "Content warning", bundle: .module, comment: "Composer field placeholder")
            ) {
                Text("Content warning", bundle: .module, comment: "Composer field label")
            }
            .textFieldStyle(.plain)
            .accessibilityIdentifier("conversation.warning")
            .padding(AlohaMetrics.space3)
            // The presets bring the same one; it is translucent, so one
            // behind both would show twice under them.
            .background(palette.surfaceRaised)
            .onChange(of: warning) { _, _ in sendError = nil }
            ContentWarningPresets(spoilerText: $warning)
        }
    }

    private var warningToggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                showsWarningField.toggle()
            }
        } label: {
            Image(
                systemName: showsWarningField
                    ? "exclamationmark.triangle.fill" : AlohaSymbol.warning
            )
            .font(.footnote)
            .foregroundStyle(palette.secondaryLabel)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("conversation.warningToggle")
        .accessibilityLabel(
            Text("Add content warning", bundle: .module, comment: "Composer action")
        )
        .accessibilityAddTraits(showsWarningField ? .isSelected : [])
        .help(Text("Add content warning", bundle: .module, comment: "Composer action"))
    }

    private var messageBar: some View {
        AlohaGlassContainer(spacing: AlohaMetrics.space2) {
            HStack(alignment: .bottom, spacing: AlohaMetrics.space2) {
                Button {
                    // The full composer, for attachments and polls. Replying to the last message keeps it direct
                    // and addressed to everybody in the thread.
                    if let last = messages.last { onAction(.reply(last)) }
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.medium))
                        .foregroundStyle(palette.secondaryLabel)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .alohaGlassEffect(.regular.interactive(), in: Circle())
                .disabled(messages.isEmpty)
                .accessibilityLabel(
                    Text("Attach", bundle: .module, comment: "Conversation composer action")
                )
                .help(Text("Attach", bundle: .module, comment: "Conversation composer action"))

                HStack(alignment: .bottom, spacing: 0) {
                    TextField(
                        String(
                            localized: "Write a message…", bundle: .module,
                            comment: "Conversation field prompt"),
                        text: draftBinding, axis: .vertical
                    )
                    .lineLimit(1...5)
                    .textFieldStyle(.plain)
                    .focused($isFieldFocused)
                    .accessibilityIdentifier("conversation.field")
                    .padding(.leading, AlohaMetrics.space3)
                    .padding(.vertical, AlohaMetrics.space2)
                    .frame(minHeight: 44)
                    .accessibilityLabel(
                        Text("Message", bundle: .module, comment: "Conversation field label")
                    )
                    .onChange(of: draftText) { _, _ in
                        // Editing the text means the last failure no longer
                        // describes what is about to be sent.
                        sendError = nil
                    }
                    warningToggle
                }
                .alohaGlassEffect(.regular, in: Capsule())

                Button {
                    Task { await send() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.onAccent)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .alohaGlassEffect(.regular.tint(palette.accent).interactive(), in: Circle())
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel(
                    Text("Send", bundle: .module, comment: "Conversation composer action")
                )
                .help(Text("Send", bundle: .module, comment: "Conversation composer action"))
            }
        }
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.vertical, AlohaMetrics.space2)
    }

    private var canSend: Bool {
        !isSending && !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Loading and sending

    private func load() async {
        let requestID = UUID()
        loadID = requestID
        updatedMessageIDs = []
        isLoading = true
        defer {
            if loadID == requestID { isLoading = false }
        }
        guard let last = conversation.lastStatus else {
            messages = []
            return
        }
        if messages.isEmpty { merge([last]) }
        do {
            async let statusTask = session.client.decode(
                Status.self, from: Endpoint.statuses.status(last.id))
            async let contextTask = session.client.decode(
                StatusContext.self, from: Endpoint.statuses.context(last.id))
            let focused = try await statusTask
            let context = try await contextTask
            guard !Task.isCancelled, loadID == requestID else { return }
            merge(context.ancestors + [focused] + context.descendants, requestID: requestID)
            errorMessage = nil
        } catch {
            // The last message is still worth showing on its own.
            guard !Task.isCancelled, loadID == requestID else { return }
            merge([last], requestID: requestID)
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Messages could not be loaded. Pull down to try again.",
                    bundle: .module)
        }
    }

    /// Everything in the thread, oldest first, without duplicates. The
    /// context of a direct status already holds only what this reader may
    /// see, so nothing is filtered out here.
    private func merge(_ incoming: [Status], requestID: UUID? = nil) {
        let requestID = requestID ?? loadID
        messages = ConversationThreadLoadMerge.merging(
            incoming, into: messages, requestID: requestID, currentRequestID: loadID,
            preservingIDs: updatedMessageIDs)
    }

    private func send() async {
        let submittedDraft = draftText
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        isSending = true
        defer { isSending = false }
        let submittedWarning = warning
        let spoiler =
            showsWarningField ? warning.trimmingCharacters(in: .whitespacesAndNewlines) : ""

        do {
            // Behind another warning it is another message, not a retry.
            let key = sendKeyBinding.wrappedValue.key(
                for: spoiler.isEmpty ? text : "\(spoiler)\n\n\(text)")
            try await post(text, behind: spoiler, idempotencyKey: key)
            sendKeyBinding.wrappedValue.forget(key)
            // Preserve anything typed while the previous message was sending.
            if draftText == submittedDraft { draftBinding.wrappedValue = "" }
            // A warning is about one message: the next starts without.
            if warning == submittedWarning {
                warning = ""
                showsWarningField = session.settings.alwaysShowContentWarningField
            }
            sendError = nil
        } catch {
            await session.handle(error)
            sendError =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized:
                        "Your message could not be sent. Your text has been kept; please try again.",
                    bundle: .module
                )
        }
    }

    /// Posts `text` into this conversation: direct, addressed to everybody in
    /// it, as a reply to the last message.
    private func post(
        _ text: String, behind warning: String = "", idempotencyKey: String
    ) async throws {
        let post = Self.message(
            addressed(text), behind: warning, answering: messages.last?.id,
            idempotencyKey: idempotencyKey)
        let sent = try await session.client.decode(
            Status.self, from: Endpoint.composing.post(post))
        merge([sent])
        try? await session.timelineStore.updateStatus(accountID: session.id, status: sent)
    }

    static func message(
        _ text: String, behind warning: String, answering id: String?, idempotencyKey: String
    ) -> StatusPost {
        StatusPost(
            text: text, visibility: .direct, spoilerText: warning.isEmpty ? nil : warning,
            sensitive: !warning.isEmpty, inReplyToID: id, idempotencyKey: idempotencyKey)
    }

    /// A direct message reaches only who it names, so every participant is
    /// mentioned unless the text already does it.
    private func addressed(_ text: String) -> String {
        let viewer = session.snapshot.handle
        var handles = others.map(\.acct)
        if let last = messages.last {
            for handle in last.replyMentions(excluding: viewer) where !handles.contains(handle) {
                handles.append(handle)
            }
        }
        let missing = handles.filter { !text.localizedCaseInsensitiveContains("@\($0)") }
        guard !missing.isEmpty else { return text }
        return missing.map { "@\($0)" }.joined(separator: " ") + " " + text
    }

    private func plainText(_ status: Status) -> String {
        RichTextCache.shared.immediatePlainText(for: status)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool = true) {
        guard !messages.isEmpty else { return }
        if animated && !reduceMotion {
            withAnimation(AlohaMotion.fadeStandard) { proxy.scrollTo("bottom", anchor: .bottom) }
        } else {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }
}

nonisolated enum ConversationThreadLoadMerge {
    static func acceptsDirectReply(_ reply: Status, to messages: [Status]) -> Bool {
        guard reply.visibility == .direct, let parentID = reply.inReplyToID else { return false }
        return messages.contains(where: { $0.id == parentID })
            && !messages.contains(where: { $0.id == reply.id })
    }

    static func merging(
        _ incoming: [Status], into messages: [Status], requestID: UUID,
        currentRequestID: UUID, preservingIDs: Set<String> = []
    ) -> [Status] {
        guard requestID == currentRequestID else { return messages }
        var byID: [String: Status] = Dictionary(
            messages.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        for status in incoming {
            if preservingIDs.contains(status.id), byID[status.id] != nil { continue }
            byID[status.id] = status
        }
        return byID.values.sorted { $0.createdAt < $1.createdAt }
    }
}

/// The `Idempotency-Key` of a message that may need more than one try.
///
/// The same words keep their key, so a send whose answer was lost is
/// recognised by the server when it is tried again instead of being posted a
/// second time. Other words are another message.
nonisolated struct RetryKey {
    private var attempt: (text: String, key: String)?

    init() {}

    mutating func key(for text: String) -> String {
        if let attempt, attempt.text == text { return attempt.key }
        let key = UUID().uuidString
        attempt = (text, key)
        return key
    }

    /// The message is out: the same words again are a new one.
    mutating func forget() { attempt = nil }

    /// Forget only the attempt that just succeeded. A newer send may have
    /// replaced the stored key while this one was still in flight.
    mutating func forget(_ key: String) {
        if attempt?.key == key { attempt = nil }
    }
}

/// A chat bubble: three round corners, and the one nearest the sender sharp.
nonisolated struct BubbleShape: Shape {
    let own: Bool

    func path(in rect: CGRect) -> Path {
        let radii = RectangleCornerRadii(
            topLeading: AlohaMetrics.cornerLarge,
            bottomLeading: own ? AlohaMetrics.cornerLarge : AlohaMetrics.cornerSmall,
            bottomTrailing: own ? AlohaMetrics.cornerSmall : AlohaMetrics.cornerLarge,
            topTrailing: AlohaMetrics.cornerLarge)
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}
