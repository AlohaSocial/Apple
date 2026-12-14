// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import SwiftUI

/// Your video channels: what a video belongs to on PeerTube. The server makes
/// one the first time you post a video; more can be made and any renamed.
public struct ChannelsView: View {
    @Environment(\.alohaPalette) private var palette

    private let session: AccountSession

    @State private var channels: [VideoChannel] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var editing: ChannelDraft?
    @State private var loadID = UUID()

    public init(session: AccountSession) {
        self.session = session
    }

    public var body: some View {
        List {
            if let errorMessage {
                errorRow(errorMessage)
            }

            ForEach(channels) { channel in
                Button {
                    editing = ChannelDraft(channel: channel)
                } label: {
                    HStack(spacing: AlohaMetrics.space3) {
                        Image(systemName: "tv")
                            .font(.title3)
                            .foregroundStyle(palette.accent)
                            .frame(width: 32)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(channel.name.isEmpty ? channel.handle : channel.name)
                                .font(AlohaType.name)
                                .foregroundStyle(palette.label)
                                .lineLimit(2)
                            Text(verbatim: "@\(channel.handle)")
                                .font(AlohaType.meta)
                                .foregroundStyle(palette.tertiaryLabel)
                            if !channel.description.isEmpty {
                                Text(channel.description)
                                    .font(.footnote)
                                    .foregroundStyle(palette.secondaryLabel)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if channel.videosCount > 0 {
                            Text(
                                "^[\(channel.videosCount) video](inflect: true)",
                                bundle: .module, comment: "Channel video count"
                            )
                            .font(AlohaType.meta)
                            .foregroundStyle(palette.tertiaryLabel)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(
                    Text("Edits the channel", bundle: .module, comment: "Accessibility hint"))
            }

            if channels.isEmpty && !isLoading && errorMessage == nil {
                ContentUnavailableView {
                    Text("No channels yet", bundle: .module, comment: "Empty channels")
                } description: {
                    Text(
                        "Your first video makes one. Or make one now and post into it.",
                        bundle: .module, comment: "Empty channels detail")
                }
            }
        }
        .alohaGround(palette)
        .navigationTitle(Text("Video channels", bundle: .module, comment: "Screen title"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    editing = ChannelDraft()
                } label: {
                    Label {
                        Text("New channel", bundle: .module, comment: "Channels action")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .sheet(item: $editing) { draft in
            ChannelEditor(draft: draft) { saved in
                await save(saved)
            }
        }
        .overlay {
            if isLoading && channels.isEmpty {
                SkeletonListRow(person: 4)
            }
        }
        .task { await load() }
        .alohaRefreshable { await load() }
    }

    private func errorRow(_ message: String) -> some View {
        HStack(spacing: AlohaMetrics.space2) {
            Image(systemName: AlohaSymbol.warning)
                .accessibilityHidden(true)
            Text(message).font(.footnote)
            Spacer()
            Button {
                Task { await load() }
            } label: {
                Text("Retry", bundle: .module, comment: "Channels retry action")
            }
            .font(.footnote.weight(.semibold))
        }
        .foregroundStyle(palette.destructive)
    }

    private func load() async {
        let requestID = UUID()
        loadID = requestID
        isLoading = true
        defer { if loadID == requestID { isLoading = false } }
        do {
            let response = try await session.client.decode(
                VideoChannelList.self, from: Endpoint.channels.all
            ).channels
            guard !Task.isCancelled, loadID == requestID else { return }
            channels = response
            errorMessage = nil
        } catch {
            guard !Task.isCancelled, loadID == requestID else { return }
            await session.handle(error)
            guard loadID == requestID else { return }
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Video channels could not be loaded. Please try again.",
                    bundle: .module)
        }
    }

    /// Every write answers the full list, so the list is what we keep.
    private func save(_ draft: ChannelDraft) async -> String? {
        let draft = draft.normalized
        loadID = UUID()
        isLoading = false
        do {
            let endpoint =
                draft.existingID.map {
                    Endpoint.channels.update($0, name: draft.name, description: draft.description)
                }
                ?? Endpoint.channels.create(
                    handle: draft.handle, name: draft.name, description: draft.description)
            let list = try await session.client.decode(VideoChannelList.self, from: endpoint)
            if !list.channels.isEmpty {
                channels = list.channels
                errorMessage = nil
            } else {
                await load()
                if let errorMessage { return errorMessage }
            }
            return nil
        } catch {
            await session.handle(error)
            return (error as? APIError)?.errorDescription
                ?? String(
                    localized: "Couldn't save that.", bundle: .module,
                    comment: "Channel save failed")
        }
    }
}

struct ChannelDraft: Identifiable {
    var existingID: String?
    var handle = ""
    var name = ""
    var description = ""
    var id: String { existingID ?? "new" }

    init() {}

    var normalized: Self {
        var result = self
        result.handle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    init(channel: VideoChannel) {
        existingID = channel.id
        handle = channel.handle
        name = channel.name
        description = channel.description
    }
}

/// One sheet for making and renaming. The handle is fixed once made.
struct ChannelEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.alohaPalette) private var palette

    @State var draft: ChannelDraft
    let onSave: (ChannelDraft) async -> String?

    @State private var isSaving = false
    @State private var errorMessage: String?

    private var isNew: Bool { draft.existingID == nil }

    private var canSave: Bool {
        let name = draft.normalized.name
        guard !name.isEmpty else { return false }
        return !isNew || isValidHandle(draft.handle)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if isNew {
                        TextField(
                            String(
                                localized: "handle", bundle: .module,
                                comment: "Channel handle placeholder"),
                            text: $draft.handle
                        )
                        #if os(iOS)
                            .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityLabel(
                            Text("Handle", bundle: .module, comment: "Channel field"))
                    } else {
                        LabeledContent {
                            Text("@\(draft.handle)", bundle: .module)
                        } label: {
                            Text("Handle", bundle: .module, comment: "Channel field")
                        }
                    }
                    TextField(
                        String(
                            localized: "Name", bundle: .module, comment: "Channel name placeholder"),
                        text: $draft.name
                    )
                    .accessibilityLabel(Text("Name", bundle: .module, comment: "Channel field"))
                    TextField(
                        String(
                            localized: "Description", bundle: .module,
                            comment: "Channel description placeholder"),
                        text: $draft.description, axis: .vertical
                    )
                    .lineLimit(2...6)
                    .accessibilityLabel(
                        Text("Description", bundle: .module, comment: "Channel field"))
                } footer: {
                    if isNew {
                        Text(
                            "The handle is the channel's address and cannot change later. Letters, numbers and underscores.",
                            bundle: .module, comment: "Channel handle explanation")
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(palette.destructive)
                    }
                }
            }
            .formStyle(.grouped)
            .alohaGround(palette)
            .disabled(isSaving)
            .navigationTitle(
                isNew
                    ? Text("New channel", bundle: .module, comment: "Screen title")
                    : Text("Edit channel", bundle: .module, comment: "Screen title")
            )
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel", bundle: .module, comment: "Sheet action")
                    }
                    .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            guard canSave, !isSaving else { return }
                            isSaving = true
                            defer { isSaving = false }
                            if let failure = await onSave(draft) {
                                errorMessage = failure
                            } else {
                                dismiss()
                            }
                        }
                    } label: {
                        if isSaving {
                            ProgressView()
                        } else {
                            Text("Save", bundle: .module, comment: "Sheet action")
                        }
                    }
                    .disabled(!canSave || isSaving)
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func isValidHandle(_ handle: String) -> Bool {
        let trimmed = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        return trimmed.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) || $0 == "_"
        }
    }
}
