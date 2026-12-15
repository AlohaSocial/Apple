// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaMedia
import AlohaModels
import AlohaNetwork
import PhotosUI
import SwiftUI

/// Your own profile, editable: the name, the pictures, the bio and its four
/// fields, and the switches that decide who finds you (docs/05 §5).
///
/// Only what changed is sent. A Nextcloud with an external identity backend
/// (LDAP, SAML) refuses a new name or picture with a 422; that is shown as
/// "your server manages your name and picture", never as a failure.
public struct EditProfileView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    private let session: AccountSession

    @State private var original: Account?
    @State private var extras = CredentialsExtras()
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?
    private enum Retry { case load, save, removeAvatar, removeHeader }
    @State private var retryAction: Retry = .load
    @State private var isPreparingAvatar = false
    @State private var isPreparingHeader = false
    @State private var photoError: String?
    @State private var managedByServer = false
    @State private var didSave = false

    // The form.
    @State private var displayName = ""
    @State private var note = ""
    @State private var fields: [Account.Field] = []
    @State private var locked = false
    @State private var discoverable = true
    @State private var indexable = true
    @State private var bot = false
    @State private var privacy: AlohaModels.Visibility = .public
    @State private var sensitive = false
    @State private var language = ""

    // Pictures picked but not yet sent.
    @State private var avatarItem: PhotosPickerItem?
    @State private var headerItem: PhotosPickerItem?
    @State private var avatarPicked: CredentialsUpdate.Picture?
    @State private var headerPicked: CredentialsUpdate.Picture?
    @State private var avatarPreview: Image?
    @State private var headerPreview: Image?

    public init(session: AccountSession) {
        self.session = session
    }

    public var body: some View {
        Form {
            if let errorMessage {
                Section {
                    // A failed first load leaves `original` nil, which makes
                    // Save impossible for as long as it stands: the way back
                    // has to be on screen, not assumed.
                    HStack(spacing: AlohaMetrics.space2) {
                        Image(systemName: AlohaSymbol.warning)
                        Text(errorMessage)
                            .font(.footnote)
                        Spacer()
                        Button {
                            Task {
                                switch retryAction {
                                case .load: await load()
                                case .save: await save()
                                case .removeAvatar: await removeAvatar()
                                case .removeHeader: await removeHeader()
                                }
                            }
                        } label: {
                            Text("Retry", bundle: .module, comment: "Error strip action")
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    .foregroundStyle(palette.destructive)
                }
            }

            if managedByServer {
                Section {
                    Label {
                        Text(
                            "Your server manages your name and picture. Change them in your Nextcloud settings.",
                            bundle: .module, comment: "Profile editing note for a managed account")
                    } icon: {
                        Image(systemName: "building.2")
                    }
                    .font(.footnote)
                }
            }

            picturesSection
            aboutSection
            fieldsSection
            reachSection
            postingSection
        }
        .formStyle(.grouped)
        .alohaGround(palette)
        .navigationTitle(Text("Edit profile", bundle: .module, comment: "Screen title"))
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await save() }
                } label: {
                    if isSaving {
                        ProgressView()
                    } else {
                        Text("Save", bundle: .module, comment: "Profile editing action")
                    }
                }
                .disabled(isSaving || isPreparingAvatar || isPreparingHeader || !hasChanges)
            }
        }
        .disabled(isLoading || isSaving)
        .overlay {
            if isLoading {
                // The shape of the form arriving: rows of fields, not a
                // spinner over a blank screen.
                SkeletonListRow(person: 5)
            }
        }
        .task { await load() }
        .onChange(of: avatarItem) { _, item in
            isPreparingAvatar = item != nil
            Task {
                let picked = await picture(from: item, name: "avatar")
                guard avatarItem == item else { return }
                avatarPicked = picked
                isPreparingAvatar = false
            }
        }
        .onChange(of: headerItem) { _, item in
            isPreparingHeader = item != nil
            Task {
                let picked = await picture(from: item, name: "header")
                guard headerItem == item else { return }
                headerPicked = picked
                isPreparingHeader = false
            }
        }
        .alohaSensoryFeedback(.success, trigger: didSave)
        .alert(
            Text(
                "Image could not be loaded", bundle: .module, comment: "Profile image failure title"
            ),
            isPresented: Binding(
                get: { photoError != nil }, set: { if !$0 { photoError = nil } }
            )
        ) {
            Button(
                String(localized: "OK", bundle: .module, comment: "Action failure dismiss"),
                role: .cancel
            ) { photoError = nil }
        } message: {
            Text(photoError ?? "")
        }
    }

    // MARK: - Sections

    private var picturesSection: some View {
        Section {
            HStack(spacing: AlohaMetrics.space3) {
                Group {
                    if let avatarPreview {
                        avatarPreview.resizable().scaledToFill()
                    } else if let original {
                        AvatarView(account: original, size: 64)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(Circle())
                // The buttons beside it carry the meaning; a preview read on
                // its own is a picture with no way to act on it.
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
                    Text("Picture", bundle: .module, comment: "Profile editing field")
                        .font(AlohaType.name)
                    HStack(spacing: AlohaMetrics.space3) {
                        PhotosPicker(selection: $avatarItem, matching: .images) {
                            Text("Choose…", bundle: .module, comment: "Profile editing action")
                        }
                        if original?.avatar != nil || avatarPicked != nil {
                            Button(role: .destructive) {
                                Task { await removeAvatar() }
                            } label: {
                                Text("Remove", bundle: .module, comment: "Profile editing action")
                            }
                        }
                    }
                    .font(.footnote)
                    .buttonStyle(.bordered)
                }
            }
            .padding(.vertical, AlohaMetrics.space1)

            VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                Group {
                    if let headerPreview {
                        headerPreview.resizable().scaledToFill()
                    } else if let original, let header = original.header {
                        RemoteImage(url: header)
                    } else {
                        LinearGradient(
                            colors: [
                                Monogram.colour(for: original?.acct ?? "", lightness: 0.46),
                                Monogram.colour(for: original?.acct ?? "", lightness: 0.30),
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .frame(height: 96)
                .frame(maxWidth: .infinity)
                .clipShape(
                    RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                )
                .accessibilityHidden(true)

                HStack(spacing: AlohaMetrics.space3) {
                    Text("Banner", bundle: .module, comment: "Profile editing field")
                        .font(AlohaType.name)
                    Spacer()
                    PhotosPicker(selection: $headerItem, matching: .images) {
                        Text("Choose…", bundle: .module, comment: "Profile editing action")
                    }
                    if original?.header != nil || headerPicked != nil {
                        Button(role: .destructive) {
                            Task { await removeHeader() }
                        } label: {
                            Text("Remove", bundle: .module, comment: "Profile editing action")
                        }
                    }
                }
                .font(.footnote)
                .buttonStyle(.bordered)
            }
            .padding(.vertical, AlohaMetrics.space1)
        } header: {
            Text("Pictures", bundle: .module, comment: "Profile editing section")
        }
    }

    private var aboutSection: some View {
        Section {
            TextField(
                String(
                    localized: "Display name", bundle: .module, comment: "Profile editing field"),
                text: $displayName)
            TextField(
                String(localized: "Bio", bundle: .module, comment: "Profile editing field"),
                text: $note, axis: .vertical
            )
            .lineLimit(3...8)
        } header: {
            Text("About you", bundle: .module, comment: "Profile editing section")
        }
    }

    private var fieldsSection: some View {
        Section {
            ForEach(fields.indices, id: \.self) { index in
                // One field per row. Side by side with a fixed 110-point
                // label column they collided as soon as the reader raised
                // their type size.
                Grid(
                    alignment: .leading,
                    horizontalSpacing: AlohaMetrics.space3,
                    verticalSpacing: AlohaMetrics.space2
                ) {
                    TextField(
                        String(
                            localized: "Label", bundle: .module,
                            comment: "Profile field name placeholder"),
                        text: fieldBinding(at: index, keyPath: \.name)
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    TextField(
                        String(
                            localized: "Content", bundle: .module,
                            comment: "Profile field value placeholder"),
                        text: fieldBinding(at: index, keyPath: \.value)
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onDelete { offsets in fields.remove(atOffsets: offsets) }

            if fields.count < 4 {
                Button {
                    fields.append(Account.Field(name: "", value: ""))
                } label: {
                    Label {
                        Text("Add a field", bundle: .module, comment: "Profile editing action")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
        } header: {
            Text("Fields", bundle: .module, comment: "Profile editing section")
        } footer: {
            Text(
                "Up to four. A link back to this profile from a site you list gets a verified mark.",
                bundle: .module, comment: "Profile fields explanation")
        }
    }

    private var reachSection: some View {
        Section {
            Toggle(isOn: $locked) {
                Text("Approve who follows you", bundle: .module, comment: "Profile editing switch")
            }
            Toggle(isOn: $discoverable) {
                Text(
                    "Suggest this account to others", bundle: .module,
                    comment: "Profile editing switch")
            }
            Toggle(isOn: $indexable) {
                Text(
                    "Let search find your public posts", bundle: .module,
                    comment: "Profile editing switch")
            }
            Toggle(isOn: $bot) {
                Text(
                    "This is an automated account", bundle: .module,
                    comment: "Profile editing switch")
            }
        } header: {
            Text("Who finds you", bundle: .module, comment: "Profile editing section")
        }
    }

    private var postingSection: some View {
        Section {
            Picker(selection: $privacy) {
                Text("Public", bundle: .module, comment: "Visibility").tag(Visibility.public)
                Text("Unlisted", bundle: .module, comment: "Visibility").tag(Visibility.unlisted)
                Text("Followers", bundle: .module, comment: "Visibility").tag(Visibility.private)
                Text("Direct message", bundle: .module, comment: "Visibility").tag(
                    Visibility.direct)
            } label: {
                Text("Who sees new posts", bundle: .module, comment: "Profile editing field")
            }

            Toggle(isOn: $sensitive) {
                Text(
                    "Mark my media sensitive by default", bundle: .module,
                    comment: "Profile editing switch")
            }

            TextField(
                String(
                    localized: "Language, e.g. en", bundle: .module,
                    comment: "Profile editing field placeholder"),
                text: $language
            )
            #if os(iOS)
                .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()

            if session.capabilities.isNextcloudSocial {
                Picker(
                    selection: Binding(
                        get: { session.settings.sensitiveMediaPolicy },
                        set: { value in
                            Task {
                                await session.updateSettings { $0.sensitiveMediaPolicy = value }
                                // Nextcloud Social keeps the choice server-side too.
                                _ = try? await session.client.send(
                                    Endpoint.instance.setExpandMedia(value.rawValue))
                            }
                        })
                ) {
                    Text("Always show", bundle: .module, comment: "Sensitive media policy").tag(
                        SensitiveMediaPolicy.showAll)
                    Text("Blur until tapped", bundle: .module, comment: "Sensitive media policy")
                        .tag(
                            SensitiveMediaPolicy.blur)
                    Text("Don't show at all", bundle: .module, comment: "Sensitive media policy")
                        .tag(
                            SensitiveMediaPolicy.hideAll)
                } label: {
                    Text(
                        "Media marked sensitive", bundle: .module, comment: "Profile editing field")
                }
            }
        } header: {
            Text("Posting defaults", bundle: .module, comment: "Profile editing section")
        } footer: {
            Text(
                "These are what a new post starts with. Every post can still be changed as you write it.",
                bundle: .module, comment: "Posting defaults explanation")
        }
    }

    // MARK: - Data

    private var hasChanges: Bool {
        guard let original else { return false }
        return !changes(from: original).isEmpty
    }

    /// Only what differs from the profile as it was loaded.
    private func changes(from account: Account) -> CredentialsUpdate {
        var update = CredentialsUpdate()
        if displayName != account.displayName { update.displayName = displayName }
        if note != (account.source?.note ?? account.note) { update.note = note }
        let cleanFields = fields.filter { !$0.name.isEmpty || !$0.value.isEmpty }
        let originalFields = (account.source?.fields ?? account.fields).map {
            Account.Field(name: $0.name, value: $0.value)
        }
        if cleanFields != originalFields { update.fields = cleanFields }
        if locked != account.locked { update.locked = locked }
        if discoverable != account.discoverable { update.discoverable = discoverable }
        if indexable != extras.indexable { update.indexable = indexable }
        if bot != account.bot { update.bot = bot }
        if privacy != (account.source?.privacy ?? .public) { update.privacy = privacy }
        if sensitive != (account.source?.sensitive ?? false) { update.sensitive = sensitive }
        let trimmedLanguage = language.trimmingCharacters(in: .whitespaces)
        if trimmedLanguage != (account.source?.language ?? "") {
            update.language = trimmedLanguage
        }
        update.avatar = avatarPicked
        update.header = headerPicked
        return update
    }

    private func load() async {
        retryAction = .load
        isLoading = true
        defer { isLoading = false }
        do {
            let raw = try await session.client.send(Endpoint.session.verifyCredentials)
            let account = try AlohaJSON.decoder.decode(Account.self, from: raw.data)
            extras =
                (try? AlohaJSON.decoder.decode(CredentialsExtras.self, from: raw.data))
                ?? CredentialsExtras()
            apply(account)
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func apply(_ account: Account) {
        original = account
        displayName = account.displayName
        note = account.source?.note ?? account.note
        fields = (account.source?.fields ?? account.fields).map {
            Account.Field(name: $0.name, value: $0.value)
        }
        locked = account.locked
        discoverable = account.discoverable
        indexable = extras.indexable
        bot = account.bot
        privacy = account.source?.privacy ?? .public
        sensitive = account.source?.sensitive ?? false
        language = account.source?.language ?? ""
        avatarPicked = nil
        headerPicked = nil
        avatarItem = nil
        headerItem = nil
        avatarPreview = nil
        headerPreview = nil
    }

    private func save() async {
        guard let original, !isSaving, !isPreparingAvatar, !isPreparingHeader else { return }
        let update = changes(from: original)
        guard !update.isEmpty else { return }
        retryAction = .save
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await session.client.decode(
                Account.self, from: Endpoint.credentials.update(update))
            if let indexable = update.indexable { extras.indexable = indexable }
            apply(saved)
            errorMessage = nil
            didSave.toggle()
            await session.refreshServerState()
        } catch let error as APIError {
            if case .unprocessable = error,
                update.displayName != nil || update.avatar != nil || update.header != nil
            {
                // The name and the pictures belong to the identity backend.
                managedByServer = true
                // Everything else still goes through.
                var rest = update
                rest.displayName = nil
                rest.avatar = nil
                rest.header = nil
                if !rest.isEmpty {
                    do {
                        let saved = try await session.client.decode(
                            Account.self, from: Endpoint.credentials.update(rest))
                        if let indexable = rest.indexable { extras.indexable = indexable }
                        apply(saved)
                        didSave.toggle()
                        await session.refreshServerState()
                    } catch {
                        await session.handle(error)
                        errorMessage =
                            (error as? APIError)?.errorDescription ?? error.localizedDescription
                        return
                    }
                }
                errorMessage = nil
            } else {
                await session.handle(error)
                errorMessage = error.errorDescription
            }
        } catch {
            await session.handle(error)
            errorMessage = error.localizedDescription
        }
    }

    private func removeAvatar() async {
        guard !isSaving else { return }
        retryAction = .removeAvatar
        guard original?.avatar != nil else {
            avatarItem = nil
            avatarPicked = nil
            avatarPreview = nil
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await session.client.decode(
                Account.self, from: Endpoint.credentials.deleteAvatar)
            original = saved
            avatarItem = nil
            avatarPicked = nil
            avatarPreview = nil
            errorMessage = nil
        } catch let error as APIError {
            if case .unprocessable = error {
                managedByServer = true
            } else {
                await session.handle(error)
                errorMessage = error.errorDescription
            }
        } catch {
            await session.handle(error)
            errorMessage = error.localizedDescription
        }
    }

    private func removeHeader() async {
        guard !isSaving else { return }
        retryAction = .removeHeader
        guard original?.header != nil else {
            headerItem = nil
            headerPicked = nil
            headerPreview = nil
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await session.client.decode(
                Account.self, from: Endpoint.credentials.deleteHeader)
            original = saved
            headerItem = nil
            headerPicked = nil
            headerPreview = nil
            errorMessage = nil
        } catch {
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func picture(
        from item: PhotosPickerItem?, name: String
    ) async -> CredentialsUpdate.Picture? {
        guard let item else { return nil }
        let data: Data
        do {
            guard let loaded = try await item.loadTransferable(type: Data.self) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            data = loaded
        } catch {
            guard !Task.isCancelled,
                name == "avatar" ? avatarItem == item : headerItem == item
            else { return nil }
            photoError = String(
                localized:
                    "Please choose another image or try downloading it from your photo library first.",
                bundle: .module
            )
            return nil
        }
        let type = item.supportedContentTypes.first
        let mimeType = type?.preferredMIMEType ?? "image/jpeg"
        let ext = type?.preferredFilenameExtension ?? "jpg"
        // A profile picture is the most public picture there is, and went up
        // with its location in it until now. It loses it the way a post's
        // pictures do, copied without recompressing (docs/07 §4); one in a
        // format that cannot be written becomes a JPEG, which every server
        // takes for an avatar.
        guard
            let cleaned = await Self.removingPersonalMetadata(
                from: data, filename: "\(name).\(ext)", mimeType: mimeType)
        else {
            photoError = String(
                localized: "That image couldn't be converted.", bundle: .module,
                comment: "Upload failure")
            return nil
        }
        let preview = Self.image(from: cleaned.data)
        guard !Task.isCancelled,
            name == "avatar" ? avatarItem == item : headerItem == item
        else { return nil }
        if name == "avatar" { avatarPreview = preview } else { headerPreview = preview }
        return CredentialsUpdate.Picture(
            data: cleaned.data, filename: cleaned.filename, mimeType: cleaned.mimeType)
    }

    @concurrent
    private static func removingPersonalMetadata(
        from data: Data, filename: String, mimeType: String
    ) async -> MediaPreparer.Prepared? {
        MediaPreparer().removingPersonalMetadata(
            fromImage: data, filename: filename, mimeType: mimeType, fallback: .jpeg)
    }

    private func fieldBinding(
        at index: Int, keyPath: WritableKeyPath<Account.Field, String>
    ) -> Binding<String> {
        Binding(
            get: { Self.fieldValue(in: fields, at: index, keyPath: keyPath) },
            set: { value in
                fields = Self.updatingField(in: fields, at: index, keyPath: keyPath, value: value)
            })
    }

    nonisolated static func fieldValue(
        in fields: [Account.Field], at index: Int, keyPath: KeyPath<Account.Field, String>
    ) -> String {
        fields.indices.contains(index) ? fields[index][keyPath: keyPath] : ""
    }

    nonisolated static func updatingField(
        in fields: [Account.Field], at index: Int,
        keyPath: WritableKeyPath<Account.Field, String>, value: String
    ) -> [Account.Field] {
        guard fields.indices.contains(index) else { return fields }
        var updated = fields
        updated[index][keyPath: keyPath] = value
        return updated
    }

    private static func image(from data: Data) -> Image? {
        #if canImport(UIKit)
            return UIImage(data: data).map { Image(uiImage: $0) }
        #elseif canImport(AppKit)
            return NSImage(data: data).map { Image(nsImage: $0) }
        #else
            return nil
        #endif
    }
}
