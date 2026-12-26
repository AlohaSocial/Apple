// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import AlohaStore
import SwiftUI

/// Pixelfed collections, where the server has them. A real reason Photos mode
/// exists rather than a filter (docs/06 §5).
public struct CollectionsView: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession
    private let accountID: String?
    private let onAction: (StatusRowAction) -> Void

    @State private var collections: [Collection] = []
    @State private var isLoading = true
    @State private var isCreating = false
    @State private var renaming: Collection?
    @State private var draftTitle = ""
    @State private var errorMessage: String?
    /// Why the collections themselves did not load, which Retry can mend.
    @State private var loadError: String?

    /// Only your own collections can be changed; somebody else's are read.
    private var isOwn: Bool {
        accountID == nil || accountID == session.snapshot.serverAccountID
    }

    public init(
        session: AccountSession, accountID: String? = nil,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.session = session
        self.accountID = accountID
        self.onAction = onAction
    }

    /// The width the grid is drawn in, so a wide iPad window fits more
    /// collections across rather than four stretched ones.
    @State private var gridWidth: CGFloat = 0

    public var body: some View {
        ScrollView {
            if let loadError {
                AlohaErrorStrip(
                    message: loadError, style: collections.isEmpty ? .placeholder : .strip
                ) {
                    Task { await load() }
                }
                .padding(.horizontal, AlohaMetrics.space3)
            }
            if let errorMessage {
                AlohaErrorStrip(message: errorMessage)
                    .padding(.horizontal, AlohaMetrics.space3)
            }

            LazyVGrid(
                columns: AlohaMetrics.gridColumns(forWidth: gridWidth),
                spacing: AlohaMetrics.space3
            ) {
                ForEach(collections) { collection in
                    NavigationLink {
                        CollectionDetailView(
                            session: session, collection: collection, isOwn: isOwn,
                            onAction: onAction)
                    } label: {
                        card(collection)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if isOwn {
                            Button {
                                draftTitle = collection.title
                                renaming = collection
                            } label: {
                                Label {
                                    Text("Rename", bundle: .module, comment: "Collection action")
                                } icon: {
                                    Image(systemName: AlohaSymbol.edit)
                                }
                            }
                            Button(role: .destructive) {
                                Task { await delete(collection) }
                            } label: {
                                Label {
                                    Text(
                                        "Delete collection", bundle: .module,
                                        comment: "Collection action")
                                } icon: {
                                    Image(systemName: AlohaSymbol.delete)
                                }
                            }
                        }
                    }
                }
            }
            .padding(AlohaMetrics.space3)

            if collections.isEmpty && !isLoading && loadError == nil {
                ContentUnavailableView {
                    Text("No collections", bundle: .module, comment: "Empty collections")
                } description: {
                    Text(
                        "Collections group photos together. Create one from any post's menu.",
                        bundle: .module, comment: "Collections explanation")
                }
                .padding(.top, AlohaMetrics.space6)
            }
        }
        .background(palette.background)
        .navigationTitle(Text("Collections", bundle: .module, comment: "Screen title"))
        .toolbar {
            if isOwn {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        draftTitle = ""
                        isCreating = true
                    } label: {
                        Label {
                            Text("New collection", bundle: .module, comment: "Collections action")
                        } icon: {
                            Image(systemName: "plus")
                        }
                    }
                    .accessibilityLabel(
                        Text("New collection", bundle: .module, comment: "Collections action"))
                }
            }
        }
        .alert(
            Text("New collection", bundle: .module, comment: "Collections action"),
            isPresented: $isCreating
        ) {
            TextField(
                String(
                    localized: "Collection name", bundle: .module,
                    comment: "Collection name placeholder"),
                text: $draftTitle)
            Button {
                Task { await create() }
            } label: {
                Text("Create", bundle: .module, comment: "Collection action")
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", bundle: .module, comment: "Collection action")
            }
        }
        .alert(
            Text("Rename collection", bundle: .module, comment: "Collection action"),
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
        ) {
            TextField(
                String(
                    localized: "Collection name", bundle: .module,
                    comment: "Collection name placeholder"),
                text: $draftTitle)
            Button {
                if let renaming { Task { await rename(renaming) } }
            } label: {
                Text("Save", bundle: .module, comment: "Collection action")
            }
            Button(role: .cancel) {
                renaming = nil
            } label: {
                Text("Cancel", bundle: .module, comment: "Collection action")
            }
        }
        .task { await load() }
        .alohaRefreshable { await load() }
    }

    private func create() async {
        let title = draftTitle.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        do {
            let created = try await session.client.decode(
                Collection.self,
                from: Endpoint.collectionsExtra.create(CollectionDraft(title: title)))
            collections.insert(created, at: 0)
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription
        }
    }

    private func rename(_ collection: Collection) async {
        let title = draftTitle.trimmingCharacters(in: .whitespaces)
        renaming = nil
        guard !title.isEmpty, title != collection.title else { return }
        do {
            let updated = try await session.client.decode(
                Collection.self,
                from: Endpoint.collectionsExtra.update(
                    collection.id,
                    CollectionDraft(title: title, description: collection.description ?? "")))
            if let index = collections.firstIndex(where: { $0.id == collection.id }) {
                collections[index] = updated
            }
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription
        }
    }

    private func delete(_ collection: Collection) async {
        let before = collections
        collections.removeAll { $0.id == collection.id }
        do {
            _ = try await session.client.send(Endpoint.collectionsExtra.delete(collection.id))
            errorMessage = nil
        } catch {
            collections = before
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription
        }
    }

    private func card(_ collection: Collection) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            RemoteImage(url: collection.thumbnail)
                .aspectRatio(1, contentMode: .fill)
                .clipShape(
                    RoundedRectangle(cornerRadius: AlohaMetrics.cornerMedium, style: .continuous))

            Text(collection.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
            Text(
                "^[\(collection.postCount) post](inflect: true)", bundle: .module,
                comment: "Collection post count"
            )
            .font(.caption)
            .foregroundStyle(palette.secondaryLabel)
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        guard session.capabilities.collections else { return }

        let endpoint =
            accountID.map { Endpoint.collections.forAccount($0) } ?? Endpoint.collections.all
        // A failed load read as "No collections", which is a different
        // thing to be told.
        do {
            collections = try await session.client.decode(
                LossyArray<Collection>.self, from: endpoint
            ).elements
            loadError = nil
        } catch {
            guard let message = LoadFailure.message(for: error) else { return }
            await session.handle(error)
            loadError = message
        }
    }
}

public struct CollectionDetailView: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession
    private let collection: Collection
    private let isOwn: Bool
    private let onAction: (StatusRowAction) -> Void

    @State private var statuses: [Status] = []

    public init(
        session: AccountSession, collection: Collection, isOwn: Bool = false,
        onAction: @escaping (StatusRowAction) -> Void
    ) {
        self.session = session
        self.collection = collection
        self.isOwn = isOwn
        self.onAction = onAction
    }

    private let columns = Array(
        repeating: GridItem(.flexible(), spacing: 2), count: 3)

    public var body: some View {
        ScrollView {
            if let description = collection.description, !description.isEmpty {
                Text(description)
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(AlohaMetrics.space3)
            }

            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(statuses) { status in
                    Button {
                        onAction(.openMedia(status: status.displayed, index: 0))
                    } label: {
                        // A collection is somebody's pictures, and a sensitive one
                        // is covered here as in the timeline. A grid has no
                        // room for a content warning, so a picture behind one
                        // is covered too rather than shown without it.
                        SensitiveThumbnail(
                            attachment: status.displayed.mediaAttachments.first,
                            isSensitive: status.displayed.sensitive
                                || status.displayed.hasContentWarning,
                            policy: session.settings.sensitiveMediaPolicy
                        )
                        .aspectRatio(1, contentMode: .fill)
                        .clipped()
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            onAction(.open(status))
                        } label: {
                            Label {
                                Text(
                                    "Open post", bundle: .module, comment: "Collection item action")
                            } icon: {
                                Image(systemName: "arrow.up.right.square")
                            }
                        }
                        if isOwn {
                            Button(role: .destructive) {
                                Task { await remove(status) }
                            } label: {
                                Label {
                                    Text(
                                        "Remove from collection", bundle: .module,
                                        comment: "Collection item action")
                                } icon: {
                                    Image(systemName: "minus.circle")
                                }
                            }
                        }
                    }
                }
            }

            if statuses.isEmpty {
                Text(
                    "Nothing in this collection yet.", bundle: .module, comment: "Empty collection"
                )
                .font(.footnote)
                .foregroundStyle(palette.tertiaryLabel)
                .padding(.top, AlohaMetrics.space6)
            }
        }
        .background(palette.background)
        .navigationTitle(collection.title)
        .onStatusesRemoved(for: session) { removal in
            statuses.removeAll { removal.removes($0) }
        }
        .task {
            statuses =
                (try? await session.client.decode(
                    LossyArray<Status>.self,
                    from: Endpoint.collections.items(collection.id)))?.elements ?? []
        }
    }

    private func remove(_ status: Status) async {
        let before = statuses
        statuses.removeAll { $0.id == status.id }
        do {
            _ = try await session.client.send(
                Endpoint.collectionsExtra.removeItem(collection.id, statusID: status.id))
        } catch {
            statuses = before
            await session.handle(error)
        }
    }
}
