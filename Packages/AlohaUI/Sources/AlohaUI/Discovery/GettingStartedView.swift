// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// The first run that helps a new account find people (docs/05 §11).
///
/// A new account lands on an empty Home. Once per account, when it follows
/// almost nobody, Home opens a short flow over it — hashtags to follow,
/// people to follow, and the follows you already have elsewhere — every step
/// skippable, and each only where the server can do it. Afterwards it is a
/// link on the empty Home.
enum GettingStarted {
    /// "Almost nobody": an account that follows this many or fewer is offered
    /// the flow. A server's own welcome account, or a colleague added on
    /// sign-up, should not take it away.
    static let followingThreshold = 2

    enum Step: Hashable, Sendable, CaseIterable {
        case interests, people, bringFollows
    }

    static func key(accountID: UUID) -> String {
        "aloha.gettingStarted.\(accountID.uuidString)"
    }

    /// Whether the flow has been decided for this account: shown, finished,
    /// skipped, or found not to be needed. Any of these, and Home no longer
    /// asks the server.
    static func isSettled(accountID: UUID, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key(accountID: accountID))
    }

    static func markSettled(accountID: UUID, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key(accountID: accountID))
    }

    static func shouldOffer(followingCount: Int, isSettled: Bool) -> Bool {
        !isSettled && followingCount <= followingThreshold
    }

    /// The steps this server can take, in order. A step whose routes are not
    /// there, or that came back with nothing, is left out, so a plain
    /// Mastodon gets the steps it can do and no dead ends.
    static func steps(hasTags: Bool, hasPeople: Bool, canBringFollows: Bool) -> [Step] {
        var steps: [Step] = []
        if hasTags { steps.append(.interests) }
        if hasPeople { steps.append(.people) }
        if canBringFollows { steps.append(.bringFollows) }
        return steps
    }

    /// The accounts being decided right now, so two Home timelines of one
    /// account — two windows — ask once.
    @MainActor static var deciding: Set<UUID> = []

    /// The accounts the flow was opened for since the app started. One that
    /// could not load is offered again, but not each time Home comes back.
    @MainActor static var offered: Set<UUID> = []

    /// What to say when the screen has nothing because its requests failed,
    /// or nil when the server did answer: it has no suggestions, or not the
    /// route. One answer with something in it is enough to go on with.
    static func loadFailure(hasContent: Bool, errors: [any Error]) -> String? {
        guard !hasContent else { return nil }
        return errors.lazy.filter { !isUnsupported($0) }
            .compactMap { LoadFailure.message(for: $0) }.first
    }

    /// The server does not have the route, or keeps it from this account.
    private static func isUnsupported(_ error: any Error) -> Bool {
        switch error as? APIError {
        case .notFound, .forbidden, .unprocessable: true
        case .server(let status, _): (400..<500).contains(status) || status == 501
        default: false
        }
    }
}

extension View {
    /// Home's part: once per account, asks the server how many people the
    /// account follows, and opens the flow when it is almost nobody.
    func offersGettingStarted(session: AccountSession, isHome: Bool) -> some View {
        modifier(GettingStartedOffer(session: session, isHome: isHome))
    }
}

private struct GettingStartedOffer: ViewModifier {
    @Environment(\.shellRequest) private var shellRequest

    let session: AccountSession
    let isHome: Bool

    func body(content: Content) -> some View {
        content.task(id: isHome ? session.id : nil) {
            guard isHome, !session.needsReauthentication,
                !GettingStarted.isSettled(accountID: session.id),
                !GettingStarted.deciding.contains(session.id),
                !GettingStarted.offered.contains(session.id)
            else { return }
            GettingStarted.deciding.insert(session.id)
            defer { GettingStarted.deciding.remove(session.id) }
            // A failure decides nothing: the next visit asks again.
            guard
                let me = try? await session.client.decode(
                    Account.self, from: Endpoint.session.verifyCredentials),
                !Task.isCancelled
            else { return }
            let offers = GettingStarted.shouldOffer(
                followingCount: me.followingCount, isSettled: false)
            if offers {
                // Settled by the flow itself, once it has something to show.
                GettingStarted.offered.insert(session.id)
                shellRequest(.open(.gettingStarted))
            } else {
                GettingStarted.markSettled(accountID: session.id)
            }
        }
    }
}

/// The flow itself: one step at a time, Back and Continue at the foot, and
/// Skip always in reach. Everything in it is an existing screen's piece —
/// the follow rows of a people list, the starter packs, the move-in tools —
/// and every link out comes back to the step it left.
public struct GettingStartedView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    @State private var steps: [GettingStarted.Step] = []
    @State private var index = 0
    @State private var isLoading = true
    @State private var errorMessage: String?

    @State private var tags: [Tag] = []
    @State private var followedTags: Set<String> = []
    @State private var busyTags: Set<String> = []
    @State private var suggestions: [Suggestion] = []
    @State private var relationships: [String: Relationship] = [:]
    @State private var packs: [StarterPack] = []

    public init(session: AccountSession, onAction: @escaping (StatusRowAction) -> Void) {
        self.session = session
        self.onAction = onAction
    }

    private var step: GettingStarted.Step? {
        steps.indices.contains(index) ? steps[index] : nil
    }

    private var isLastStep: Bool { index >= steps.count - 1 }

    public var body: some View {
        List {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else if let errorMessage {
                AlohaErrorStrip(message: errorMessage, style: .placeholder) {
                    isLoading = true
                    Task { await load() }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else if let step {
                switch step {
                case .interests: interestsStep
                case .people: peopleStep
                case .bringFollows: bringFollowsStep
                }
            } else {
                nothingToSuggest
            }
        }
        .listStyle(.plain)
        .alohaGround(palette)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: index)
        .navigationTitle(Text("Get started", bundle: .module, comment: "Screen title"))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: finish) {
                    Text("Skip", bundle: .module, comment: "Leave the getting started flow")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryLabel)
                }
                .accessibilityIdentifier("gettingStartedSkip")
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !isLoading, errorMessage == nil { footer }
        }
        .task { await load() }
    }

    // MARK: - Steps

    private func heading(_ title: Text, _ detail: Text) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            if let step {
                let symbol =
                    switch step {
                    case .interests: "number"
                    case .people: "person.2.fill"
                    case .bringFollows: "person.crop.circle.badge.plus"
                    }
                Image(systemName: symbol)
                    .font(.title2).foregroundStyle(palette.accent)
                    .frame(width: 52, height: 52)
                    .alohaGlassEffect(.regular, in: Circle())
                    .padding(.bottom, 8).accessibilityHidden(true)
            }
            title
                .font(.title.bold())
                .foregroundStyle(palette.label)
                .accessibilityAddTraits(.isHeader)
            detail
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
        }
        .padding(.vertical, AlohaMetrics.space2)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder
    private var interestsStep: some View {
        heading(
            Text("What are you into?", bundle: .module, comment: "Getting started step title"),
            Text(
                "Follow a few hashtags, and posts that use them show up on Home.",
                bundle: .module, comment: "Getting started interests step detail"))
        FlowLayout(spacing: AlohaMetrics.space2) {
            ForEach(tags) { tag in
                tagChip(tag)
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func tagChip(_ tag: Tag) -> some View {
        let isFollowing = followedTags.contains(tag.id)
        return Button {
            Task { await toggle(tag) }
        } label: {
            HStack(spacing: AlohaMetrics.space1) {
                if isFollowing {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(verbatim: "#\(tag.name)")
                    .font(.subheadline)
            }
            .foregroundStyle(isFollowing ? palette.accent : palette.label)
            .padding(.horizontal, AlohaMetrics.space3)
            .frame(minHeight: 36)
            .background(
                isFollowing ? palette.accent.opacity(0.12) : palette.surface, in: Capsule()
            )
            .overlay(Capsule().strokeBorder(isFollowing ? .clear : palette.separator))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busyTags.contains(tag.id))
        .accessibilityLabel(
            isFollowing
                ? Text("Unfollow #\(tag.name)", bundle: .module, comment: "Hashtag follow button")
                : Text("Follow #\(tag.name)", bundle: .module, comment: "Hashtag follow button")
        )
        .accessibilityAddTraits(isFollowing ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private var peopleStep: some View {
        heading(
            Text("People to follow", bundle: .module, comment: "Getting started step title"),
            Text(
                "Suggested by your server. You can unfollow anyone later.",
                bundle: .module, comment: "Getting started people step detail"))
        ForEach(suggestions) { suggestion in
            FollowableAccountRow(
                account: suggestion.account,
                relationship: relationships[suggestion.account.id],
                session: session, onAction: onAction
            ) { relationships[$0.id] = $0 }
            .listRowBackground(Color.clear)
        }
        if !packs.isEmpty {
            Section {
                ForEach(packs.prefix(4)) { pack in
                    NavigationLink(value: Route.starterPack(slug: pack.slug)) {
                        packRow(pack)
                    }
                    .listRowBackground(Color.clear)
                }
                if packs.count > 4 {
                    NavigationLink(value: Route.starterPacks) {
                        Text("All starter packs", bundle: .module, comment: "Getting started link")
                            .font(.footnote)
                            .foregroundStyle(palette.secondaryLabel)
                    }
                    .listRowBackground(Color.clear)
                }
            } header: {
                Text("Starter packs", bundle: .module, comment: "Getting started section")
            }
        }
    }

    private func packRow(_ pack: StarterPack) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(pack.name)
                .font(.subheadline.weight(.medium))
            Text(
                "^[\(pack.size) account](inflect: true)", bundle: .module,
                comment: "Starter pack size"
            )
            .font(.caption)
            .foregroundStyle(palette.tertiaryLabel)
        }
        .padding(.vertical, AlohaMetrics.space1)
    }

    @ViewBuilder
    private var bringFollowsStep: some View {
        heading(
            Text("Bring your people", bundle: .module, comment: "Getting started step title"),
            Text(
                "Already on Instagram, Bluesky or another server? Follow the same people here.",
                bundle: .module, comment: "Getting started import step detail"))
        NavigationLink(value: Route.migration) {
            Label {
                Text(
                    "From another account or Instagram", bundle: .module,
                    comment: "Getting started import link")
            } icon: {
                Image(systemName: "shippingbox")
                    .foregroundStyle(palette.secondaryLabel)
            }
        }
        .listRowBackground(Color.clear)
        if session.bluesky.isAvailable {
            NavigationLink(value: Route.blueskySettings) {
                Label {
                    Text("From Bluesky", bundle: .module, comment: "Getting started import link")
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .foregroundStyle(palette.secondaryLabel)
                }
            }
            .listRowBackground(Color.clear)
        }
    }

    /// A server with no trends, no suggestions and none of the move-in
    /// tools still has a directory and a search.
    @ViewBuilder
    private var nothingToSuggest: some View {
        heading(
            Text("Find people to follow", bundle: .module, comment: "Getting started step title"),
            Text(
                "Your server has no suggestions yet. Search for people you know, or look around.",
                bundle: .module, comment: "Getting started fallback detail"))
        NavigationLink(value: Route.explore) {
            Text("Look around", bundle: .module, comment: "Getting started fallback link")
        }
        .listRowBackground(Color.clear)
    }

    private var footer: some View {
        HStack(spacing: AlohaMetrics.space3) {
            if index > 0 {
                Button {
                    index -= 1
                } label: {
                    Text("Back", bundle: .module, comment: "Getting started action")
                }
                .alohaGlassButtonStyle()
            }
            Spacer(minLength: 0)
            if steps.count > 1 {
                Text(
                    "Step \(index + 1) of \(steps.count)", bundle: .module,
                    comment: "Getting started progress"
                )
                .font(.caption)
                .foregroundStyle(palette.tertiaryLabel)
            }
            Spacer(minLength: 0)
            Button {
                if isLastStep || step == nil { finish() } else { index += 1 }
            } label: {
                if isLastStep || step == nil {
                    Text("Done", bundle: .module, comment: "Getting started action")
                } else {
                    Text("Continue", bundle: .module, comment: "Getting started action")
                }
            }
            .alohaGlassProminentButtonStyle()
            .controlSize(.large)
            .tint(palette.accent)
            .accessibilityIdentifier("gettingStartedNext")
        }
        .padding(.horizontal, AlohaMetrics.space4)
        .padding(.vertical, AlohaMetrics.space2)
        .frame(maxWidth: 680)
    }

    // MARK: - Actions

    private func finish() {
        GettingStarted.markSettled(accountID: session.id)
        dismiss()
    }

    /// Everything the steps need, asked at once; whatever does not answer
    /// takes its step with it. Nothing at all, because the requests failed,
    /// is an error to try again from rather than a server without
    /// suggestions — and leaves the flow to be offered another time.
    private func load() async {
        guard isLoading else { return }
        let isNextcloud = session.capabilities.isNextcloudSocial
        async let trending = answer(Tag.self, from: Endpoint.search.trendingTags(limit: 16))
        async let followed = answer(Tag.self, from: Endpoint.tags.followed(limit: 50))
        async let suggested = answer(Suggestion.self, from: Endpoint.search.suggestions)
        async let starterPacks: Result<[StarterPack], any Error> =
            isNextcloud
            ? answer(StarterPack.self, from: Endpoint.discovery.starterPacks) : .success([])

        let (tagAnswer, suggestionAnswer, packAnswer) = await (trending, suggested, starterPacks)
        let followedAnswer = await followed
        // Left before it answered: coming back loads it again.
        guard !Task.isCancelled else { return }

        var errors: [any Error] = []
        func value<T>(_ result: Result<[T], any Error>) -> [T] {
            switch result {
            case .success(let elements): return elements
            case .failure(let error):
                errors.append(error)
                return []
            }
        }
        tags = value(tagAnswer)
        suggestions = value(suggestionAnswer)
            .filter { $0.account.id != session.snapshot.serverAccountID }
        packs = value(packAnswer)
        followedTags = Set(((try? followedAnswer.get()) ?? []).map(\.id))

        errorMessage = GettingStarted.loadFailure(
            hasContent: !tags.isEmpty || !suggestions.isEmpty || !packs.isEmpty, errors: errors)
        guard errorMessage == nil else {
            isLoading = false
            return
        }
        await loadRelationships()

        steps = GettingStarted.steps(
            hasTags: !tags.isEmpty, hasPeople: !suggestions.isEmpty || !packs.isEmpty,
            canBringFollows: isNextcloud)
        isLoading = false
        GettingStarted.markSettled(accountID: session.id)
    }

    private func answer<Element: Decodable & Sendable>(
        _ type: Element.Type, from endpoint: Endpoint
    ) async -> Result<[Element], any Error> {
        do {
            return .success(
                try await session.client.decode(LossyArray<Element>.self, from: endpoint).elements)
        } catch {
            return .failure(error)
        }
    }

    private func loadRelationships() async {
        let ids = suggestions.map(\.account.id)
        guard !ids.isEmpty else { return }
        let found =
            (try? await session.client.decode(
                LossyArray<Relationship>.self, from: Endpoint.accounts.relationships(ids)))?
            .elements ?? []
        for relationship in found { relationships[relationship.id] = relationship }
    }

    private func toggle(_ tag: Tag) async {
        let wasFollowing = followedTags.contains(tag.id)
        busyTags.insert(tag.id)
        defer { busyTags.remove(tag.id) }
        if wasFollowing { followedTags.remove(tag.id) } else { followedTags.insert(tag.id) }
        do {
            let updated = try await session.client.decode(
                Tag.self,
                from: wasFollowing
                    ? Endpoint.tags.unfollow(tag.name) : Endpoint.tags.follow(tag.name))
            if updated.following == false { followedTags.remove(tag.id) }
            if updated.following == true { followedTags.insert(tag.id) }
        } catch {
            if wasFollowing { followedTags.insert(tag.id) } else { followedTags.remove(tag.id) }
            await session.handle(error)
        }
    }
}
