// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

/// Public posts from one place: a header with the name and country, then a
/// grid of the pictures, with the text-only posts listed beneath.
public struct PlaceView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.mediaTransition) private var mediaTransition

    private let id: String
    private let session: AccountSession
    private let onAction: (StatusRowAction) -> Void

    @State private var place: Status.StatusPlace?
    @State private var statuses: [Status] = []
    @State private var next: URL?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var loadID = UUID()
    @State private var retryOlder = false
    /// The reader's filters, in the public context: a place's posts are
    /// anyone's who was there.
    @State private var verdicts = FilterVerdicts(context: .public)

    public init(
        id: String, session: AccountSession,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.id = id
        self.session = session
        self.onAction = onAction
    }

    /// Left out at drawing rather than at loading, so the page cursor still
    /// counts what the server sent.
    private var shown: [Status] { verdicts.kept(statuses) }
    private var withMedia: [Status] { shown.filter { $0.displayed.hasMedia } }
    private var withoutMedia: [Status] { shown.filter { !$0.displayed.hasMedia } }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 1.5), count: 3)

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                header

                if let errorMessage, !isLoading {
                    VStack(spacing: AlohaMetrics.space2) {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(palette.destructive)
                        Button {
                            Task {
                                if retryOlder { await loadMore() } else { await load() }
                            }
                        } label: {
                            Text("Retry", bundle: .module, comment: "Place retry action")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .disabled(isLoading)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, AlohaMetrics.space3)
                }

                if !withMedia.isEmpty {
                    LazyVGrid(columns: columns, spacing: 1.5) {
                        ForEach(withMedia) { status in
                            cell(status)
                                .onAppear {
                                    if status.id == shown.last?.id { Task { await loadMore() } }
                                }
                        }
                    }
                }

                LazyVStack(spacing: 0) {
                    ForEach(withoutMedia) { status in
                        StatusRow(
                            status: status,
                            policy: session.settings.sensitiveMediaPolicy,
                            localHost: session.snapshot.instanceHost,
                            filterWarning: verdicts.warning(for: status),
                            canReact: session.capabilities.emojiReactions,
                            showsCounts: session.settings.showPopularityCounts,
                            onAction: onAction
                        )
                        .padding(.horizontal, AlohaMetrics.space4)
                        .statusRowInteractions(status, session: session, onAction: onAction)
                        .onAppear {
                            if status.id == shown.last?.id { Task { await loadMore() } }
                        }
                        Divider().padding(.leading, AlohaMetrics.space4)
                    }
                }

                if statuses.isEmpty && !isLoading && errorMessage == nil {
                    ContentUnavailableView {
                        Text("Nothing from here yet", bundle: .module, comment: "Empty place")
                    } description: {
                        Text(
                            "Public posts tagged with this place appear here.",
                            bundle: .module, comment: "Place empty detail")
                    }
                    .padding(.top, AlohaMetrics.space6)
                }
                if isLoading && !statuses.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
            }
        }
        .background(palette.background)
        .environment(\.filterVerdicts, verdicts)
        .onStatusesRemoved(for: session) { removal in
            statuses.removeAll { removal.removes($0) }
        }
        .overlay {
            if isLoading && statuses.isEmpty { ProgressView() }
        }
        .navigationTitle(title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
        .alohaRefreshable { await load() }
    }

    /// The fetched name, and the screen's own word for a place when the
    /// fetch has not answered — never an empty bar.
    private var title: Text {
        if let name = place?.name, !name.isEmpty { return Text(verbatim: name) }
        return Text("Place", bundle: .module, comment: "Place fallback title")
    }

    private var header: some View {
        HStack(spacing: AlohaMetrics.space3) {
            Image(systemName: "mappin.and.ellipse")
                .font(.title)
                .foregroundStyle(palette.accent)
                .frame(width: 44, height: 44)
                .background(palette.surfaceRaised, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    place?.name
                        ?? String(
                            localized: "Place", bundle: .module, comment: "Place fallback title")
                )
                .font(AlohaType.display)
                if let country = place?.country, !country.isEmpty {
                    Text(country)
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryLabel)
                }
                Text("Public posts made here.", bundle: .module, comment: "Place description")
                    .font(AlohaType.meta)
                    .foregroundStyle(palette.tertiaryLabel)
            }
            Spacer()
        }
        .padding(.horizontal, AlohaMetrics.space4)
        .padding(.top, AlohaMetrics.space3)
    }

    private func cell(_ status: Status) -> some View {
        let first = status.displayed.mediaAttachments.first
        // A square has no room for a filter's warning, so a post one matched
        // is covered as a sensitive one is; opening it shows both.
        let isCovered =
            (status.displayed.sensitive
                && !session.settings.sensitiveMediaPolicy.allowsAutomaticReveal)
            || verdicts.warning(for: status) != nil
        return Button {
            onAction(.openMedia(status: status.displayed, index: 0))
        } label: {
            RemoteImage(
                url: first?.displayImageURL, blurhash: first?.blurhash,
                accessibilityText: isCovered ? nil : first?.description
            )
            .aspectRatio(1, contentMode: .fill)
            .overlay { if isCovered { Rectangle().fill(.ultraThinMaterial) } }
            .overlay(alignment: .bottomTrailing) {
                if first?.isVideo == true && !isCovered {
                    Image(systemName: "play.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.black.opacity(0.6), in: Circle())
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
        }
        .buttonStyle(.plain)
        .mediaTransitionSource(id: first?.id ?? status.id, in: mediaTransition)
    }

    private func load() async {
        let request = UUID()
        loadID = request
        isLoading = true
        errorMessage = nil
        retryOlder = false
        defer { if loadID == request { isLoading = false } }
        async let placeTask = session.client.decode(
            Status.StatusPlace.self, from: Endpoint.statusExtras.place(id))
        do {
            let page = try await session.client.page(
                LossyArray<Status>.self, from: Endpoint.statusExtras.placeStatuses(id), limit: 20)
            await verdicts.prepare(page.value.elements, session: session)
            guard !Task.isCancelled, loadID == request else { return }
            statuses = page.value.elements
            next = page.mayHaveMore ? page.link.next : nil
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, loadID == request else { return }
            await session.handle(error)
            guard !Task.isCancelled, loadID == request else { return }
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Posts from this place could not be loaded. Please try again.",
                    bundle: .module)
        }
        // The place itself is worth showing even when its posts failed.
        let loadedPlace = try? await placeTask
        guard !Task.isCancelled, loadID == request else { return }
        place = loadedPlace
    }

    private func loadMore() async {
        guard let next, !isLoading else { return }
        let request = loadID
        isLoading = true
        errorMessage = nil
        defer { if loadID == request { isLoading = false } }
        do {
            let page = try await session.client.page(
                LossyArray<Status>.self, following: next, limit: 20)
            await verdicts.warm(page.value.elements)
            guard !Task.isCancelled, loadID == request else { return }
            let known = Set(statuses.map(\.id))
            statuses += page.value.elements.filter { !known.contains($0.id) }
            self.next = page.mayHaveMore ? page.link.next : nil
            errorMessage = nil
        } catch {
            // The cursor is left where it was, so the next scroll tries again.
            guard !Task.isCancelled, loadID == request else { return }
            await session.handle(error)
            guard !Task.isCancelled, loadID == request else { return }
            retryOlder = true
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "More posts could not be loaded. Please try again.", bundle: .module)
        }
    }
}
