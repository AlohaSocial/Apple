// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaIntelligence
import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

public struct SettingsView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.alohaPalette) private var palette
    @Environment(\.signInAgain) private var signInAgain
    @AppStorage(LinkOpening.externalKey) private var opensLinksExternally = false

    /// Finds a switch without knowing which page it is on.
    @State private var settingsQuery = ""

    /// Whether the form shows `section` now. The root shows only the
    /// accounts, with a row for each group below them; a search shows every
    /// section it finds — its title or the words somebody might type looking
    /// for it, in their own language ("dark" finds Appearance, and so does
    /// "dunkel"). See `SettingsSection`.
    private func shows(_ section: SettingsSection) -> Bool {
        if let shownSections { return shownSections.contains(section) }
        if settingsQuery.isEmpty { return section == .accounts }
        return section.matches(settingsQuery)
    }

    /// The sections this form shows: one, as a pane of the Mac's Settings
    /// window (`SettingsWindowView`), or a group's, as the page its row on
    /// the root opens. `nil` is the root, with its search field.
    private let shownSections: Set<SettingsSection>?

    /// The group whose page this is, if it is one.
    private let group: SettingsGroup?

    /// Whether this is the root: the accounts, the group rows, the search.
    private var isRoot: Bool { shownSections == nil }

    private var hasAnyMatch: Bool {
        SettingsSection.allCases.contains(where: shows)
    }

    /// The host comes from the server, so the string is not ours to trust: a
    /// name the URL parser refuses is a link with nowhere to go, and there is
    /// no forced URL that could be asked for one. The scheme and port are
    /// read from the stored API base so a private-network `http` server opens
    /// over `http` rather than a connection that can only fail.
    private func serverDestination(_ session: AccountSession) -> URL? {
        guard
            let url = URL(string: session.capabilities.apiBase.originString),
            url.host != nil
        else { return nil }
        return url
    }

    /// The shell's sheets carry the same guard: with no active account there
    /// is no session to build the next screen from, so the presentation reads
    /// back as not presented rather than going up with an empty body.
    private func whenSignedIn(_ binding: Binding<Bool>) -> Binding<Bool> {
        let hasSession = environment.activeSession != nil
        return Binding(
            get: { hasSession && binding.wrappedValue },
            set: { binding.wrappedValue = hasSession && $0 })
    }

    private let onAddAccount: () -> Void
    @State private var cacheSize = 0
    @State private var isShowingNextcloudConnect = false
    @State private var isShowingShortcuts = false
    /// The introduction, revisited: a person who has already signed in has no
    /// other way to see the tour again, and it is the only place the app
    /// explains itself.
    @State private var isShowingIntroduction = false
    /// The account a sign-out confirmation is about. `nil` while no
    /// confirmation is on screen.
    @State private var signOutSession: AccountSession?

    public init(onAddAccount: @escaping () -> Void) {
        self.onAddAccount = onAddAccount
        self.shownSections = nil
        self.group = nil
    }

    init(section: SettingsSection, onAddAccount: @escaping () -> Void) {
        self.onAddAccount = onAddAccount
        self.shownSections = [section]
        self.group = nil
    }

    init(group: SettingsGroup, onAddAccount: @escaping () -> Void) {
        self.onAddAccount = onAddAccount
        self.shownSections = Set(group.sections)
        self.group = group
    }

    public var body: some View {
        @Bindable var environment = environment

        Form {
            if group == nil, let session = environment.activeSession, session.needsAccountSetup {
                AccountSetupBanner(session: session)
            }

            if shows(.accounts) {
                accountsSection
            }

            if isRoot && settingsQuery.isEmpty {
                groupRows
            }

            if shows(.appearance) {
                appearanceSection
            }

            if let session = environment.activeSession {
                if shows(.yourAccount) {
                    yourAccountSection(session)
                }
                if shows(.feeds) {
                    feedsSection(session)
                }
                if shows(.timeline) {
                    timelineSection(session)
                }
                if shows(.nextcloud) {
                    nextcloudSection(session)
                }
                if shows(.media) {
                    mediaSection(session)
                }
                if shows(.notifications) {
                    notificationsSection(session)
                    syncSection(session)
                }
                if shows(.posting) {
                    composerSection(session)
                    #if os(iOS)
                        WatchQuickRepliesSection()
                    #endif
                }
            }

            if shows(.intelligence) {
                intelligenceSection
            }

            if !settingsQuery.isEmpty && !hasAnyMatch {
                ContentUnavailableView.search(text: settingsQuery)
            }

            if shows(.storage) {
                Section {
                    LabeledContent {
                        Text(cacheSize.formatted(.byteCount(style: .file)))
                    } label: {
                        Text("Cached media", bundle: .module, comment: "Settings item")
                    }

                    Button(role: .destructive) {
                        Task {
                            await ImageLoader.shared.clear()
                            cacheSize = await ImageLoader.shared.currentDiskSize()
                        }
                    } label: {
                        Text("Clear cache", bundle: .module, comment: "Settings action")
                    }
                } header: {
                    Text("Storage", bundle: .module, comment: "Settings section")
                }
            }

            if shows(.content) {
                Section {
                    NavigationLink(value: Route.filters) {
                        Label {
                            Text("Filtered words", bundle: .module, comment: "Settings item")
                        } icon: {
                            Image(systemName: "line.3.horizontal.decrease")
                        }
                    }
                    NavigationLink(value: Route.safety) {
                        Label {
                            Text("Blocked and muted", bundle: .module, comment: "Settings item")
                        } icon: {
                            Image(systemName: AlohaSymbol.block)
                        }
                    }
                    NavigationLink(value: Route.notificationRequests) {
                        Label {
                            Text("Filtered activities", bundle: .module, comment: "Settings item")
                        } icon: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                        }
                    }
                    // The notification policy screen is only shown when the server
                    // supports it (Mastodon 4.3+ / Nextcloud Social with v2).
                    if let session = environment.activeSession,
                        session.capabilities.notificationPolicy
                    {
                        NavigationLink(value: Route.notificationPolicy) {
                            Label {
                                Text("Activity policy", bundle: .module, comment: "Settings item")
                            } icon: {
                                Image(systemName: "lock.shield")
                            }
                        }
                    }
                    // Drafts, scheduled posts and posts waiting for review
                    // are on your profile's Drafts tab, as on the web.
                    if let session = environment.activeSession,
                        session.capabilities.isNextcloudSocial
                    {
                        AIContentFilterRow(session: session)
                        FilesCommentsRow(session: session)
                        BlueskySettingsRows(session: session)
                    }
                    // Every server: kept on Aloha Social, on the device elsewhere.
                    if let session = environment.activeSession {
                        BreakReminderSettingsRow(session: session)
                    }
                } header: {
                    Text("Content", bundle: .module, comment: "Settings section")
                }
            }

            if shows(.soundAndTouch) {
                sensesSection
            }

            if let session = environment.activeSession,
                session.capabilities.isNextcloudSocial,
                shows(.moderation)
            {
                moderationSection(session)
            }

            if let session = environment.activeSession,
                shows(.deleteAccount),
                session.capabilities.isNextcloudSocial || serverDestination(session) != nil
            {
                Section {
                    if session.capabilities.isNextcloudSocial {
                        // Nextcloud Social can do this over the API, so the
                        // reader never has to ask an administrator — which
                        // means explaining to a colleague why.
                        NavigationLink(value: Route.deleteAccount) {
                            Text(
                                "Delete my Social account", bundle: .module,
                                comment: "Settings action"
                            )
                            .foregroundStyle(palette.destructive)
                        }
                    } else if let serverURL = serverDestination(session) {
                        Link(destination: serverURL) {
                            Text(
                                "Delete my account on this server", bundle: .module,
                                comment: "Settings action")
                        }
                    }
                } footer: {
                    if session.capabilities.isNextcloudSocial {
                        Text(
                            "Your posts and follows go, every server that knew you is told, and your Nextcloud account is untouched.",
                            bundle: .module, comment: "Account deletion explanation")
                    } else {
                        Text(
                            "Signing out removes everything from this device. Deleting the account itself happens on \(session.snapshot.instanceHost), because that is where it lives.",
                            bundle: .module, comment: "Account deletion explanation")
                    }
                }
            }

            if shows(.about) {
                Section {
                    LabeledContent {
                        Text(verbatim: "1.0")
                    } label: {
                        Text("Version", bundle: .module, comment: "Settings item")
                    }
                    Link(destination: URL(string: "https://github.com/AlohaSocial/Apple")!) {
                        Text("Source code", bundle: .module, comment: "Settings item")
                    }
                    Link(destination: URL(string: "https://aloha.social/privacy")!) {
                        Text(
                            "Privacy policy",
                            bundle: .module,
                            comment:
                                "Settings item that opens the app's privacy policy on the project's website"
                        )
                    }
                    Link(
                        destination: URL(string: "https://github.com/AlohaSocial/Apple/issues")!
                    ) {
                        Text("Contact the developer", bundle: .module, comment: "Settings item")
                    }
                    if environment.activeSession != nil {
                        NavigationLink(value: Route.serverInfo) {
                            Label {
                                Text("About this server", bundle: .module, comment: "Settings item")
                            } icon: {
                                Image(systemName: "server.rack")
                            }
                        }
                    }
                    Button {
                        isShowingIntroduction = true
                    } label: {
                        Label {
                            Text("Show the introduction", bundle: .module, comment: "Settings item")
                        } icon: {
                            Image(systemName: "sparkles")
                        }
                    }

                    Button {
                        isShowingShortcuts = true
                    } label: {
                        Label {
                            Text("Keyboard shortcuts", bundle: .module, comment: "Settings item")
                        } icon: {
                            Image(systemName: "keyboard")
                        }
                    }
                } header: {
                    Text("About", bundle: .module, comment: "Settings section")
                } footer: {
                    Text(
                        "Aloha Social is open source under the MIT license.",
                        bundle: .module, comment: "Settings footer")
                }
            }
        }
        .formStyle(.grouped)
        .alohaGround(palette)
        .modifier(SettingsSearchField(query: $settingsQuery, isShown: isRoot))
        .navigationTitle(
            group.map { Text(verbatim: $0.title) }
                ?? Text("Settings", bundle: .module, comment: "Screen title")
        )
        .sheet(isPresented: $isShowingShortcuts) { ShortcutHelpView() }
        .sheet(isPresented: $isShowingIntroduction) {
            // The introduction, as a tour of what the app is: adding an
            // account is its own row below, so this is not a sign-in path.
            WelcomeView()
                .alohaTheme(environment.theme, metrics: environment.metrics)
        }
        .sheet(isPresented: whenSignedIn($isShowingNextcloudConnect)) {
            if let session = environment.activeSession {
                NextcloudConnectView(session: session)
            }
        }
        .confirmationDialog(
            Text("Sign out?", bundle: .module, comment: "Sign-out confirmation"),
            isPresented: Binding(
                get: { signOutSession != nil },
                set: { if !$0 { signOutSession = nil } }),
            presenting: signOutSession
        ) { session in
            Button(
                String(localized: "Sign out", bundle: .module, comment: "Settings action"),
                role: .destructive
            ) {
                Task { await environment.removeAccount(session.id) }
            }
        } message: { session in
            Text(signOutMessage(for: session))
        }
        .task { cacheSize = await ImageLoader.shared.currentDiskSize() }
    }

    /// Everything about who you are on the server, the way Nextcloud Social's
    /// own settings page lists it: profile first, then what hangs off it.
    private func yourAccountSection(_ session: AccountSession) -> some View {
        Section {
            NavigationLink(value: Route.editProfile) {
                Label {
                    Text("Edit profile", bundle: .module, comment: "Settings item")
                } icon: {
                    Image(systemName: AlohaSymbol.profile)
                }
            }
            NavigationLink(value: Route.featuredTags) {
                Label {
                    Text("Featured hashtags", bundle: .module, comment: "Settings item")
                } icon: {
                    Image(systemName: AlohaSymbol.hashtag)
                }
            }
            if session.capabilities.isNextcloudSocial {
                NavigationLink(value: Route.channels) {
                    Label {
                        Text("Video channels", bundle: .module, comment: "Settings item")
                    } icon: {
                        Image(systemName: "tv")
                    }
                }
                NavigationLink(value: Route.migration) {
                    Label {
                        Text("Moving your account", bundle: .module, comment: "Settings item")
                    } icon: {
                        Image(systemName: "shippingbox")
                    }
                }
                NavigationLink(value: Route.authorizedApps) {
                    Label {
                        Text("Authorized apps", bundle: .module, comment: "Settings item")
                    } icon: {
                        Image(systemName: "key")
                    }
                }
                NavigationLink(value: Route.annualReport) {
                    Label {
                        Text("Your year", bundle: .module, comment: "Settings item")
                    } icon: {
                        Image(systemName: "calendar")
                    }
                }
                // Beside Your year, and named as the web app names it: as
                // "Looking back" under Content it read like a second name
                // for the same thing.
                NavigationLink(value: Route.memories) {
                    Label {
                        Text("On this day", bundle: .module, comment: "Settings item")
                    } icon: {
                        Image(systemName: "calendar.badge.clock")
                    }
                }
            }
        } header: {
            Text("Your account", bundle: .module, comment: "Settings section")
        }
    }

    /// Sound and touch, per device. Nothing here goes to the server: both are
    /// about the phone or the Mac in front of the reader.
    private var sensesSection: some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { Senses.shared.soundsEnabled },
                    set: { Senses.shared.soundsEnabled = $0 })
            ) {
                Text("Play sounds", bundle: .module, comment: "Settings item")
            }

            // Its own row rather than a neighbour inside the switch's: in the
            // switch's row VoiceOver read the preview as part of the toggle,
            // and a tap anywhere on the row flipped the setting instead.
            HStack {
                Spacer(minLength: 0)
                Button {
                    Senses.shared.play(.like)
                } label: {
                    Label {
                        Text("Listen", bundle: .module, comment: "Settings action")
                    } icon: {
                        Image(systemName: AlohaSymbol.play)
                    }
                }
                .buttonStyle(.borderless)
            }

            Toggle(
                isOn: Binding(
                    get: { Senses.shared.hapticsEnabled },
                    set: { Senses.shared.hapticsEnabled = $0 })
            ) {
                #if os(macOS)
                    Text(
                        "Trackpad feedback", bundle: .module,
                        comment: "Settings item: the Force Touch trackpad taps back at moments")
                #else
                    Text("Vibrate", bundle: .module, comment: "Settings item")
                #endif
            }
        } header: {
            Text("Sound & touch", bundle: .module, comment: "Settings section")
        } footer: {
            Text(
                "A soft tick when you like something, a breath of air when a post goes out, and a chime when a direct message arrives while the app is open. Sounds are off until you turn them on.",
                bundle: .module, comment: "Senses explanation")
        }
    }

    /// The moderator's screens. Shown only where the server could serve them;
    /// everything behind the row says plainly when it is not yours to see.
    private func moderationSection(_ session: AccountSession) -> some View {
        Section {
            NavigationLink(value: Route.moderation) {
                Label {
                    Text("Moderation", bundle: .module, comment: "Settings item")
                } icon: {
                    Image(systemName: "shield.lefthalf.filled")
                }
            }
        } header: {
            Text("Moderation", bundle: .module, comment: "Settings section")
        } footer: {
            Text(
                "Only an administrator of this Nextcloud can act on reports and accounts. Everything else about running the instance stays in its administration page.",
                bundle: .module, comment: "Moderation section explanation")
        }
    }

    private func nextcloudSection(_ session: AccountSession) -> some View {
        Section {
            Button {
                isShowingNextcloudConnect = true
            } label: {
                HStack {
                    Label {
                        Text("Your Nextcloud", bundle: .module, comment: "Settings item")
                    } icon: {
                        Image(systemName: "cloud")
                    }
                    Spacer()
                    Text(
                        session.hasNextcloudConnection
                            ? String(
                                localized: "Connected", bundle: .module, comment: "Nextcloud state")
                            : String(
                                localized: "Not connected", bundle: .module,
                                comment: "Nextcloud state")
                    )
                    .font(.caption)
                    .foregroundStyle(palette.secondaryLabel)
                }
            }
            .buttonStyle(.plain)

            if session.isPushActive {
                Label {
                    Text("Notifications are pushed", bundle: .module, comment: "Push state")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                }
                .font(.footnote)
                .foregroundStyle(palette.boost)
            }

            if session.hasNextcloudConnection {
                DraftSyncSettingsRow(session: session)
            }

            // Draws nothing where the server has no backups (a 404).
            BackupSettingsRow(session: session)
        } header: {
            Text("Nextcloud", bundle: .module, comment: "Settings section")
        } footer: {
            Text(
                "Connecting your Nextcloud lets you attach files already on it, and lets notifications be pushed instead of polled.",
                bundle: .module, comment: "Nextcloud settings explanation")
        }
    }

    /// How the feeds read: what your home feed shows, where a refresh leaves
    /// you, what a swipe does. "Reading", as the web app's Settings calls it.
    ///
    /// These preferences were stored and read by the timeline but had no
    /// screen: `showBoosts`, `showReplies`, `restoreTimelinePosition` and
    /// `showNewPostsPill` all changed behaviour with no way to change them,
    /// and "Show numbers" sat under Media, where it is not about media at
    /// all. Every switch here now exists (docs/05 §2).
    private func timelineSection(_ session: AccountSession) -> some View {
        Section {
            // What shapes the For you scope, where the web app keeps it:
            // Settings → Reading → For you.
            if session.capabilities.isNextcloudSocial {
                NavigationLink(value: Route.interests) {
                    Label {
                        Text("For you", bundle: .module, comment: "Settings item")
                    } icon: {
                        Image(systemName: "sparkles")
                    }
                }
            }

            Toggle(
                isOn: Binding(
                    get: { session.settings.showBoosts },
                    set: { value in
                        Task { await session.updateSettings { $0.showBoosts = value } }
                    })
            ) {
                Text("Show boosts", bundle: .module, comment: "Settings item")
            }

            Toggle(
                isOn: Binding(
                    get: { session.settings.showReplies },
                    set: { value in
                        Task { await session.updateSettings { $0.showReplies = value } }
                    })
            ) {
                Text("Show replies", bundle: .module, comment: "Settings item")
            }

            // "Show numbers" lives in Appearance, where docs/05 §9 puts it:
            // it is about how much the app shows, next to density and the
            // reading options, not about what the feed does.

            Toggle(
                isOn: Binding(
                    get: { session.settings.showNewPostsPill },
                    set: { value in
                        Task { await session.updateSettings { $0.showNewPostsPill = value } }
                    })
            ) {
                Text("New posts pill", bundle: .module, comment: "Settings item")
            }

            Toggle(
                isOn: Binding(
                    get: { session.settings.restoreTimelinePosition },
                    set: { value in
                        Task { await session.updateSettings { $0.restoreTimelinePosition = value } }
                    })
            ) {
                Text("Return to where I was", bundle: .module, comment: "Settings item")
            }

            #if !os(macOS)
                Toggle(isOn: $opensLinksExternally) {
                    Text(
                        "Open links in the browser",
                        bundle: .module,
                        comment: "Settings item: links leave the app instead of opening over it")
                }
            #endif

            swipePicker(
                Text(
                    "Swipe right",
                    bundle: .module,
                    comment: "Settings item: the action a swipe from the leading edge performs"),
                selection: session.settings.leadingSwipeAction
            ) { value in
                Task { await session.updateSettings { $0.leadingSwipeAction = value } }
            }
            swipePicker(
                Text(
                    "Swipe left",
                    bundle: .module,
                    comment: "Settings item: the action a swipe from the trailing edge performs"),
                selection: session.settings.trailingSwipeAction
            ) { value in
                Task { await session.updateSettings { $0.trailingSwipeAction = value } }
            }
        } header: {
            Text("Reading", bundle: .module, comment: "Settings section")
        } footer: {
            Text(
                "Off, the new-posts pill disappears and every refresh scrolls to the top instead of holding your place.",
                bundle: .module, comment: "Home feed section explanation")
        }
    }

    /// Mail's choice, for posts: which action a swipe from each edge
    /// performs, or none. In a right-to-left language the edges swap, and
    /// so does what "right" means here, because the list swaps them too.
    private func swipePicker(
        _ title: Text, selection: AccountSettings.SwipeAction,
        onChange: @escaping @Sendable (AccountSettings.SwipeAction) -> Void
    ) -> some View {
        Picker(selection: Binding(get: { selection }, set: onChange)) {
            ForEach(AccountSettings.SwipeAction.allCases, id: \.self) { action in
                swipeActionTitle(action).tag(action)
            }
        } label: {
            title
        }
    }

    private func swipeActionTitle(_ action: AccountSettings.SwipeAction) -> Text {
        switch action {
        case .none:
            Text("Nothing", bundle: .module, comment: "Swipe action setting: the edge does nothing")
        case .reply: Text("Reply", bundle: .module, comment: "Swipe action setting")
        case .favourite: Text("Like", bundle: .module, comment: "Swipe action setting")
        case .boost: Text("Boost", bundle: .module, comment: "Swipe action setting")
        case .bookmark: Text("Bookmark", bundle: .module, comment: "Swipe action setting")
        }
    }

    private func mediaSection(_ session: AccountSession) -> some View {
        Section {
            Toggle(
                isOn: Binding(
                    get: { session.settings.autoplayVideo },
                    set: { value in
                        Task { await session.updateSettings { $0.autoplayVideo = value } }
                    })
            ) {
                Text("Autoplay video", bundle: .module, comment: "Settings item")
            }

            Toggle(
                isOn: Binding(
                    get: { session.settings.startMuted },
                    set: { value in Task { await session.updateSettings { $0.startMuted = value } }
                    })
            ) {
                Text("Start muted", bundle: .module, comment: "Settings item")
            }

            Picker(
                selection: Binding(
                    get: { session.settings.sensitiveMediaPolicy },
                    set: { value in
                        Task { await session.updateSettings { $0.sensitiveMediaPolicy = value } }
                    })
            ) {
                Text("Always show", bundle: .module, comment: "Sensitive media policy").tag(
                    SensitiveMediaPolicy.showAll)
                Text("Blur until tapped", bundle: .module, comment: "Sensitive media policy").tag(
                    SensitiveMediaPolicy.blur)
                Text("Don't show at all", bundle: .module, comment: "Sensitive media policy").tag(
                    SensitiveMediaPolicy.hideAll)
            } label: {
                Text("Sensitive media", bundle: .module, comment: "Settings item")
            }
        } header: {
            Text("Media", bundle: .module, comment: "Settings section")
        } footer: {
            // The cost is stated in one line rather than hidden.
            Text(
                "Videos play automatically, including on cellular.", bundle: .module,
                comment: "Autoplay footnote")
        }
    }

    private func notificationsSection(_ session: AccountSession) -> some View {
        Section {
            Picker(
                selection: Binding(
                    get: { session.settings.notificationDeliveryMode },
                    set: { value in
                        updateDelivery(session) { $0.notificationDeliveryMode = value }
                    })
            ) {
                Text("As they arrive", bundle: .module, comment: "Notification delivery mode")
                    .tag(AccountSettings.NotificationDeliveryMode.immediate)
                Text("In a digest", bundle: .module, comment: "Notification delivery mode")
                    .tag(AccountSettings.NotificationDeliveryMode.digest)
            } label: {
                Text("Delivery", bundle: .module, comment: "Notification delivery mode")
            }

            if session.settings.notificationDeliveryMode == .digest {
                Section {
                    ForEach(session.settings.digestTimes.indices, id: \.self) { idx in
                        Stepper(
                            value: Binding(
                                get: { session.settings.digestTimes[idx] },
                                set: { value in
                                    // The edited copy has to be written back:
                                    // it used to be dropped, so the stepper
                                    // moved and the time never changed.
                                    updateDelivery(session) { settings in
                                        guard settings.digestTimes.indices.contains(idx)
                                        else { return }
                                        settings.digestTimes[idx] = max(0, min(23, value))
                                    }
                                }),
                            in: 0...23
                        ) {
                            Text(
                                "Digest \(idx + 1): \(session.settings.digestTimes[idx]):00",
                                bundle: .module, comment: "Digest schedule accessibility label")
                        }
                    }

                    Button {
                        updateDelivery(session) { settings in
                            if settings.digestTimes.count < 4 {
                                settings.digestTimes.append(
                                    min(23, (settings.digestTimes.last ?? 8) + 2))
                            }
                        }
                    } label: {
                        Label {
                            Text("Add digest time", bundle: .module, comment: "Settings action")
                        } icon: {
                            Image(systemName: "plus")
                        }
                    }
                    .disabled(session.settings.digestTimes.count >= 4)

                    if session.settings.digestTimes.count > 1 {
                        Button(role: .destructive) {
                            updateDelivery(session) { settings in
                                if settings.digestTimes.count > 1 {
                                    settings.digestTimes.removeLast()
                                }
                            }
                        } label: {
                            Label {
                                Text(
                                    "Remove last digest time", bundle: .module,
                                    comment: "Settings action")
                            } icon: {
                                Image(systemName: "minus")
                            }
                        }
                    }
                } header: {
                    Text("Digest times", bundle: .module, comment: "Settings section")
                } footer: {
                    Text(
                        "Notifications are grouped and delivered at these hours (local time). Direct messages and mentions from accounts you follow always come through immediately. Quiet hours override digest times.",
                        bundle: .module, comment: "Digest times explanation")
                }
            }

            // Quiet hours (existing fields, now exposed)
            Section {
                HStack {
                    Text("Quiet hours start", bundle: .module, comment: "Settings item")
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { session.settings.quietHoursStart ?? 22 },
                            set: { value in
                                updateDelivery(session) { settings in
                                    settings.quietHoursStart = value
                                    // Quiet hours are a start and an end; one
                                    // without the other is none at all.
                                    if settings.quietHoursEnd == nil { settings.quietHoursEnd = 7 }
                                }
                            })
                    ) {
                        ForEach(0..<24) { hour in
                            Text(verbatim: "\(hour):00").tag(hour)
                        }
                    }
                    .pickerStyle(.menu)
                }
                HStack {
                    Text("Quiet hours end", bundle: .module, comment: "Settings item")
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { session.settings.quietHoursEnd ?? 7 },
                            set: { value in
                                updateDelivery(session) { settings in
                                    settings.quietHoursEnd = value
                                    if settings.quietHoursStart == nil {
                                        settings.quietHoursStart = 22
                                    }
                                }
                            })
                    ) {
                        ForEach(0..<24) { hour in
                            Text(verbatim: "\(hour):00").tag(hour)
                        }
                    }
                    .pickerStyle(.menu)
                }
            } header: {
                Text("Quiet hours", bundle: .module, comment: "Settings section")
            } footer: {
                Text(
                    "During quiet hours no notifications are delivered. Digest times that fall within quiet hours are skipped; the badge updates at the next digest time.",
                    bundle: .module, comment: "Quiet hours explanation")
            }

            // Hourly bundles: the server's own setting, shown only where the
            // server's answer names it (an older Aloha Social does not).
            if let bundles = session.hourlyBatching {
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { bundles },
                            set: { value in Task { await session.setHourlyBatching(value) } })
                    ) {
                        Text(
                            "Bundle likes, boosts and follows into one notification an hour",
                            bundle: .module,
                            comment: "Settings switch for the server's hourly notification bundles"
                        )
                    }
                } footer: {
                    Text(
                        "Your server holds back pushes for likes, boosts, follows, poll results and quotes, and sends one summary each hour. Mentions, direct messages and follow requests still arrive at once.",
                        bundle: .module, comment: "Hourly notification bundles explanation")
                }
            }

            #if os(iOS)
                LiveActivitySettingsSection()
            #endif
        } header: {
            Text("When to tell you", bundle: .module, comment: "Settings section")
        } footer: {
            Text(
                "\"As they arrive\" is the default. \"In a digest\" batches notifications at your chosen hours; DMs and mentions from people you follow always break through.",
                bundle: .module, comment: "Notifications section explanation")
        }
        .task { await session.loadNotificationDeliveryIfNeeded() }
    }

    /// A notification setting, here and — on Aloha Social — on the server,
    /// which delivers the Nextcloud notifications by the same schedule.
    private func updateDelivery(
        _ session: AccountSession, _ transform: @escaping @Sendable (inout AccountSettings) -> Void
    ) {
        Task {
            await session.updateSettings(transform)
            await session.pushNotificationDelivery()
        }
    }

    /// How often the account is checked for new activity, and on which
    /// networks (docs/08 §3). Both lived in the settings model with nothing
    /// to change them; the sync engine follows a change at once, a manual
    /// account included, so there is nothing to restart here.
    private func syncSection(_ session: AccountSession) -> some View {
        Section {
            Picker(
                selection: Binding(
                    get: { session.settings.pollFrequency },
                    set: { value in
                        Task { await session.updateSettings { $0.pollFrequency = value } }
                    })
            ) {
                Text("Often", bundle: .module, comment: "Sync frequency").tag(
                    AccountSettings.PollFrequency.frequent)
                Text("Normally", bundle: .module, comment: "Sync frequency").tag(
                    AccountSettings.PollFrequency.normal)
                Text("To save battery", bundle: .module, comment: "Sync frequency")
                    .tag(AccountSettings.PollFrequency.batterySaver)
                Text("Only when I refresh", bundle: .module, comment: "Sync frequency")
                    .tag(AccountSettings.PollFrequency.manual)
            } label: {
                Text("Check for new activity", bundle: .module, comment: "Settings item")
            }

            Toggle(
                isOn: Binding(
                    get: { session.settings.syncOverWiFiOnly },
                    set: { value in
                        Task { await session.updateSettings { $0.syncOverWiFiOnly = value } }
                    })
            ) {
                Text("Only on Wi-Fi", bundle: .module, comment: "Settings item")
            }
        } header: {
            Text("Checking for new activity", bundle: .module, comment: "Settings section")
        } footer: {
            Text(
                "Less often saves battery and data. On mobile data with \"Only on Wi-Fi\" on, notifications and the badge still update; timelines wait for Wi-Fi.",
                bundle: .module, comment: "Sync settings explanation")
        }
    }

    private func composerSection(_ session: AccountSession) -> some View {
        Section {
            Picker(
                selection: Binding(
                    get: { session.settings.defaultVisibility },
                    set: { value in
                        Task { await session.updateSettings { $0.defaultVisibility = value } }
                    })
            ) {
                Text("Public", bundle: .module, comment: "Visibility").tag(Visibility.public)
                Text("Unlisted", bundle: .module, comment: "Visibility").tag(Visibility.unlisted)
                Text("Followers", bundle: .module, comment: "Visibility").tag(Visibility.private)
            } label: {
                Text("Who sees new posts", bundle: .module, comment: "Settings item")
            }

            Toggle(
                isOn: Binding(
                    get: { session.settings.warnAboutMissingAltText },
                    set: { value in
                        Task { await session.updateSettings { $0.warnAboutMissingAltText = value } }
                    })
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        "Warn about missing descriptions", bundle: .module, comment: "Settings item"
                    )
                    Text(
                        "Before posting a photo without a description, ask once whether to add one.",
                        bundle: .module, comment: "Settings explanation"
                    )
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
                }
            }
        } header: {
            Text("Posting", bundle: .module, comment: "Settings section")
        }
    }

    @ViewBuilder
    private var intelligenceSection: some View {
        let availability = environment.intelligence.availability
        // Hidden entirely on an ineligible device; shown disabled with a reason
        // where the model exists but is not ready (docs/10 §2).
        if availability.shouldShowSettingsSection {
            Section {
                LabeledContent {
                    Text(
                        availability.isAvailable
                            ? String(
                                localized: "On this device", bundle: .module,
                                comment: "Intelligence state")
                            : String(
                                localized: "Unavailable", bundle: .module,
                                comment: "Intelligence state"))
                } label: {
                    Text("Writing help", bundle: .module, comment: "Settings item")
                }
                .disabled(!availability.isAvailable)
            } header: {
                Text("Intelligence", bundle: .module, comment: "Settings section")
            } footer: {
                if let explanation = availability.explanation {
                    Text(explanation)
                } else {
                    Text(
                        "These run entirely on this device. Nothing you write is sent to Aloha Social or anyone else.",
                        bundle: .module, comment: "Intelligence privacy footnote")
                }
            }
        }
    }
}

extension SettingsView {
    /// A handle is not a sentence. Read aloud it should be words, not
    /// punctuation — "alice at cloud.example.test".
    /// Appearance: the theme, the density, and the reading options.
    ///
    /// docs/05 §9 puts "show/hide counts" here, beside density and the reading
    /// options: it is about how much the app shows, not about what a feed
    /// does. Extracted from the body so the compiler can check the builder.
    @ViewBuilder private var appearanceSection: some View {
        @Bindable var environment = environment
        Section {
            // Not on visionOS, where every window is the system's glass and
            // there is one palette for it (`AlohaTheme.isChoosable`).
            if AlohaTheme.isChoosable {
                Picker(selection: $environment.theme) {
                    ForEach(AlohaTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                } label: {
                    Text("Theme", bundle: .module, comment: "Settings item")
                }
            }

            Picker(selection: $environment.metrics.density) {
                Text("Compact", bundle: .module, comment: "Density").tag(
                    AlohaMetrics.Density.compact)
                Text("Comfortable", bundle: .module, comment: "Density").tag(
                    AlohaMetrics.Density.comfortable)
                Text("Spacious", bundle: .module, comment: "Density").tag(
                    AlohaMetrics.Density.spacious)
            } label: {
                Text("Density", bundle: .module, comment: "Settings item")
            }

            if let session = environment.activeSession {
                Toggle(
                    isOn: Binding(
                        get: { session.settings.showPopularityCounts },
                        set: { value in
                            // On Aloha Social the switch is the server's too:
                            // it hides counts by default, for every client.
                            Task { await session.setShowsCounts(value) }
                        })
                ) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show the numbers", bundle: .module, comment: "Settings item")
                        Text(
                            "Reply, boost and like counts, follower and post counts, and view counts.",
                            bundle: .module, comment: "Settings explanation"
                        )
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryLabel)
                    }
                }
            }

            Toggle(isOn: $environment.metrics.useSerifBody) {
                Text("Serif body text", bundle: .module, comment: "Settings item")
            }

            #if os(iOS)
                AppIconPicker()
            #endif
        } header: {
            Text("Appearance", bundle: .module, comment: "Settings section")
        } footer: {
            if environment.serverAccent != nil {
                Text(
                    "The accent color comes from your Nextcloud, so the app looks like the server it is signed in to.",
                    bundle: .module, comment: "Where the accent colour comes from")
            }
        }
    }

    /// Which feeds get a screen. Every feed the server supports starts on —
    /// signing in no longer asks (docs/03 §8) — and this is where to change it.
    ///
    /// Extracted from the body because the compiler refuses to type-check a
    /// builder this large ("unable to type-check in reasonable time"), which is
    /// the same problem the account row solved one level down.
    private func feedsSection(_ session: AccountSession) -> some View {
        Section {
            ForEach(FeedMode.offered.filter { session.capabilities.supports($0) }) { mode in
                Toggle(isOn: feedBinding(mode, session: session)) {
                    Label {
                        Text(feedTitle(mode))
                    } icon: {
                        Image(systemName: mode.symbolName)
                    }
                }
                // The shell always needs one feed: switching the last one off
                // is refused rather than repaired afterwards.
                .disabled(session.settings.enabledModes == [mode])
            }
        } header: {
            Text("Feeds", bundle: .module, comment: "Settings section")
        } footer: {
            Text(
                "Each feed is its own screen. Only what this server can source is offered.",
                bundle: .module, comment: "Feeds section explanation")
        }
    }

    private func feedBinding(_ mode: FeedMode, session: AccountSession) -> Binding<Bool> {
        Binding(
            get: { session.settings.enabledModes.contains(mode) },
            set: { value in
                Task { await setFeedEnabled(mode, enabled: value, session: session) }
            })
    }

    private func setFeedEnabled(_ mode: FeedMode, enabled: Bool, session: AccountSession) async {
        var modes = session.settings.enabledModes
        if enabled {
            if !modes.contains(mode) { modes.append(mode) }
        } else {
            modes.removeAll { $0 == mode }
        }
        guard !modes.isEmpty else { return }
        // The sidebar and the tab bar both read this order.
        let ordered = FeedMode.offered.filter { modes.contains($0) }
        await session.updateSettings { $0.enabledModes = ordered }
    }

    private func feedTitle(_ mode: FeedMode) -> String {
        switch mode {
        case .home: String(localized: "My Feed", bundle: .module, comment: "Feed mode")
        case .photos: String(localized: "Photos", bundle: .module, comment: "Feed mode")
        case .video: String(localized: "Videos", bundle: .module, comment: "Feed mode")
        case .shorts: String(localized: "Shorts", bundle: .module, comment: "Feed mode")
        case .news: String(localized: "News", bundle: .module, comment: "Feed mode")
        case .audio: String(localized: "Audio", bundle: .module, comment: "Feed mode")
        }
    }

    /// A row for each group, under the accounts: the Mac's panes, a page
    /// each, instead of every switch in one scroll.
    private var groupRows: some View {
        Section {
            ForEach(SettingsGroup.allCases.filter(isAvailable), id: \.self) { group in
                NavigationLink(value: Route.settingsGroup(group)) {
                    Label {
                        Text(verbatim: group.title)
                    } icon: {
                        IconTile(group.symbolName, size: 28)
                    }
                }
                .accessibilityIdentifier("settings.group.\(group)")
            }
        }
    }

    /// A group with nothing to show right now — signed out, most of them —
    /// has no row rather than a page that is empty.
    private func isAvailable(_ group: SettingsGroup) -> Bool {
        group.sections.contains { $0.isAvailable(in: environment) }
    }

    private func signOutMessage(for session: AccountSession) -> String {
        String(
            localized:
                "This removes \(session.snapshot.bestDisplayName) from this device and deletes its drafts. Your posts stay on the server.",
            bundle: .module, comment: "Sign-out explanation")
    }

    /// The accounts section: one row per account, the way in, and the explicit
    /// way out.
    @ViewBuilder private var accountsSection: some View {
        @Bindable var environment = environment
        let activeAccountID = environment.activeSession?.id
        Section {
            ForEach(environment.sessions) { session in
                accountRow(session, isActiveAccount: session.id == activeAccountID)
                    .swipeActions {
                        // Not `.destructive`: that role takes the row away
                        // at once, before the question is answered.
                        Button {
                            signOutSession = session
                        } label: {
                            Text("Sign out", bundle: .module, comment: "Settings action")
                        }
                        .tint(palette.destructive)
                    }
            }

            Button(action: onAddAccount) {
                Text("Add account…", bundle: .module, comment: "Settings action")
            }

            // The explicit way out. Removing used to hide inside a swipe
            // action, which is why nobody found it.
            if let activeID = activeAccountID,
                let active = environment.sessions.first(where: { $0.id == activeID })
            {
                Button(role: .destructive) {
                    signOutSession = active
                } label: {
                    Text("Sign out", bundle: .module, comment: "Settings action")
                }
            }
        } header: {
            Text("Accounts", bundle: .module, comment: "Settings section")
        } footer: {
            if environment.activeSession != nil {
                Text(
                    "Signing out removes the account from this device and deletes its drafts. Your posts stay on the server.",
                    bundle: .module, comment: "Sign-out explanation")
            }
        }
    }

    /// One account row: face, name, handle, and a check when it is the active
    /// one. Extracted from the accounts section because a builder this large
    /// is more than the compiler will check in one go — the check and the
    /// reauth badge are the part of the row that is a fact, not layout.
    ///
    /// An expired account's row signs it in again rather than only switching
    /// to it: switching to an account that cannot load anything is never what
    /// the red "Sign in again" beside it asked for, and success makes it the
    /// active account anyway.
    private func accountRow(_ session: AccountSession, isActiveAccount: Bool) -> some View {
        Button {
            if session.needsReauthentication {
                signInAgain(session.id)
            } else {
                environment.setActiveAccount(session.id)
            }
        } label: {
            HStack(spacing: AlohaMetrics.space3) {
                AvatarView(
                    account: session.snapshot.asAccount,
                    size: AlohaMetrics().avatarSize
                )
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(session.snapshot.bestDisplayName).font(.body)
                    Text(session.snapshot.qualifiedHandle)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryLabel)
                }
                Spacer()
                if session.needsReauthentication {
                    Label {
                        Text("Sign in again", bundle: .module, comment: "Account state")
                    } icon: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.destructive)
                }
                if isActiveAccount {
                    Image(systemName: "checkmark")
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accountLabel(session))
        .accessibilityValue(
            session.needsReauthentication
                ? Text(
                    "Sign-in expired", bundle: .module,
                    comment: "Accessibility value for an expired account")
                : Text(verbatim: "")
        )
        .accessibilityHint(
            session.needsReauthentication
                ? Text(
                    "Opens your server's sign-in page",
                    bundle: .module, comment: "Accessibility hint for an expired account row")
                : Text(verbatim: "")
        )
        .accessibilityAddTraits(
            isActiveAccount
                ? [.isButton, .isSelected] : .isButton
        )
    }

    fileprivate func accountLabel(_ session: AccountSession) -> Text {
        let handle = session.snapshot.qualifiedHandle
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .replacingOccurrences(of: "@", with: " at ")
        return Text(
            "\(session.snapshot.bestDisplayName), \(handle)",
            bundle: .module, comment: "Accessibility label for an account row")
    }
}

/// The form's own search field — left out where the form is one pane of
/// several and the list of panes is what gets searched.
private struct SettingsSearchField: ViewModifier {
    @Binding var query: String
    let isShown: Bool

    func body(content: Content) -> some View {
        if isShown {
            content.searchable(
                text: $query,
                placement: .automatic,
                prompt: Text("Search settings", bundle: .module, comment: "Settings search field")
            )
        } else {
            content
        }
    }
}

extension SettingsSection {
    /// Whether the form has anything to show for this section right now: the
    /// same conditions the form itself applies, so a list of sections does
    /// not offer an empty pane.
    @MainActor
    func isAvailable(in environment: AppEnvironment) -> Bool {
        let session = environment.activeSession
        switch self {
        case .accounts, .appearance, .storage, .content, .soundAndTouch, .about:
            return true
        case .yourAccount, .feeds, .timeline, .nextcloud, .media, .notifications, .posting:
            return session != nil
        case .intelligence:
            return environment.intelligence.availability.shouldShowSettingsSection
        case .moderation:
            return session?.capabilities.isNextcloudSocial == true
        case .deleteAccount:
            guard let session else { return false }
            if session.capabilities.isNextcloudSocial { return true }
            return URL(string: session.capabilities.apiBase.originString)?.host != nil
        }
    }

    /// The symbol on the section's tile in the Mac's Settings sidebar.
    var tileSymbolName: String {
        switch self {
        case .accounts: "person.2.fill"
        case .appearance: "paintbrush.fill"
        case .yourAccount: "person.fill"
        case .feeds: "square.stack.fill"
        case .timeline: "list.bullet"
        case .nextcloud: "cloud.fill"
        case .media: "photo.fill"
        case .notifications: "bell.badge.fill"
        case .posting: "square.and.pencil"
        case .intelligence: "sparkles"
        case .storage: "internaldrive.fill"
        case .content: "line.3.horizontal.decrease"
        case .soundAndTouch: "speaker.wave.2.fill"
        case .moderation: "shield.lefthalf.filled"
        case .deleteAccount: "trash.fill"
        case .about: "info"
        }
    }
}
