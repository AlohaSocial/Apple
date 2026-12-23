// SPDX-License-Identifier: MIT

import AlohaMedia
import AlohaModels
import AlohaNetwork
import Foundation
import OSLog
import Observation
import UniformTypeIdentifiers

/// Uploads attachments for the composer, one pre-flight at a time.
@MainActor
@Observable
public final class ComposerUploader {
    public private(set) var attachments: [MediaAttachment] = []
    public private(set) var progress = UploadProgress()
    public private(set) var errorMessage: String?

    /// Which adjustment each picture is showing, by attachment id. The
    /// preview is a shader on the thumbnail; the bytes are only redrawn when
    /// the choice settles.
    public private(set) var filters: [String: PhotoFilter] = [:]

    private let session: AccountSession
    private let preparer = MediaPreparer()
    private let logger = Logger(subsystem: "social.aloha.app", category: "upload")

    /// The picture as it was chosen, kept so a filter can be applied to the
    /// original rather than to an already-filtered copy — flicking from Vivid
    /// to Faded must not stack the two.
    ///
    /// On disk rather than in memory: ten pictures at this server's ceiling is
    /// a hundred megabytes, and a composer is not worth that.
    private var originals: [String: Original] = [:]

    /// Attachments that belong to a post already, which the media route will
    /// not update any more.
    private var attachedIDs: Set<String> = []

    private struct Original {
        var url: URL
        var filename: String
        var mimeType: String
    }

    public init(session: AccountSession) {
        self.session = session
    }

    /// A composer closed without posting is let go, never reset, and its
    /// originals went with nothing: each one a full-size picture left in the
    /// temporary folder.
    isolated deinit {
        for original in originals.values {
            try? FileManager.default.removeItem(at: original.url)
        }
    }

    /// Spatial photos that went up with both eyes, by attachment id: what
    /// the composer marks "Spatial", and what the filters leave alone.
    public private(set) var spatialIDs: Set<String> = []

    /// Making a picture ready — copying its metadata out, or writing it
    /// again when it has to be — is the heaviest thing the composer does, a
    /// 48-megapixel HEIC decode at worst, so it runs off the main actor,
    /// where it used to stall typing and scrolling while it worked.
    @concurrent
    private static func prepareForUpload(
        _ data: Data, filename: String, mimeType: String, limits: ServerLimits,
        with preparer: MediaPreparer
    ) async -> MediaPreparer.ImageUpload {
        preparer.prepareForUpload(
            image: data, filename: filename, mimeType: mimeType, limits: limits)
    }

    private var limits: ServerLimits { session.capabilities.limits }

    public var canAddMore: Bool { attachments.count < limits.maxMediaAttachments }

    /// Files on their way up, counted from the moment one is handed over —
    /// converting a picture can take longer than sending it — until it is
    /// attached or has failed. An attachment joins `attachments` only once it
    /// is up, so a post made meanwhile would go without it, and the upload
    /// finishing after would belong to nothing.
    public private(set) var activeUploads = 0
    @ObservationIgnored private var settledWaiters: [CheckedContinuation<Void, Never>] = []

    /// Whether anything is still on its way: a file going up, or a video the
    /// server is still processing (which Mastodon refuses to attach).
    public var isBusy: Bool { activeUploads > 0 || !processing.isEmpty }

    /// Returns once every upload under way has landed or failed.
    public func uploadsSettled() async {
        guard activeUploads > 0 else { return }
        await withCheckedContinuation { settledWaiters.append($0) }
    }

    /// Counts `work` as an upload under way: what a picker does while it is
    /// still fetching the file it will hand over, which for a picture kept in
    /// iCloud takes longer than the upload.
    public func whileFetching(_ work: () async -> Void) async {
        beginUpload()
        defer { endUpload() }
        await work()
    }

    private func beginUpload() { activeUploads += 1 }

    private func endUpload() {
        activeUploads -= 1
        guard activeUploads == 0 else { return }
        let waiters = settledWaiters
        settledWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Concurrency cap of two, as docs/07 §4 prescribes — more than that on a
    /// phone connection makes every upload slower rather than the batch faster.
    ///
    /// A picture goes up as it is whenever the server takes its type — HEIC
    /// included, and a spatial photo with both its eyes — and is only
    /// written again when the server does not take it, or it is over the
    /// limit: as HEIC, or as JPEG on a server without HEIC
    /// (`UploadPreflight.imagePlan`).
    ///
    /// Nothing goes up with the place it was taken or the name of the person
    /// who took it: a picture loses its GPS, IPTC and identifying EXIF here,
    /// copied out without recompressing it, a video in `add(fileAt:)`, and
    /// one written again loses all of it anyway. There is no setting to keep
    /// them: a place is shared by adding one to the post, where the person
    /// can see it.
    public func add(data: Data, filename: String, mimeType: String) async {
        // The metadata comes off a video file to file, which is how it goes.
        guard !mimeType.hasPrefix("video/") else {
            await add(videoData: data, filename: filename, mimeType: mimeType)
            return
        }
        guard canAddMore else { return }
        beginUpload()
        defer { endUpload() }

        guard mimeType.hasPrefix("image/") else {
            // Audio, and anything else that is neither: sent as it is when
            // the server takes it, refused with the reason otherwise.
            switch UploadPreflight.check(fileSize: data.count, mimeType: mimeType, limits: limits)
            {
            case .ready:
                await send(data, filename: filename, mimeType: mimeType)
            case .needsTranscode(_, let target):
                errorMessage = String(
                    localized: "That file has to be \(target) for your server.",
                    bundle: .module, comment: "Upload needs a conversion this app cannot do")
            case let verdict:
                errorMessage = UploadPreflight.explanation(for: verdict)
            }
            return
        }

        switch await Self.prepareForUpload(
            data, filename: filename, mimeType: mimeType, limits: limits, with: preparer)
        {
        case .ready(let prepared, let isSpatial):
            await send(
                prepared.data, filename: prepared.filename, mimeType: prepared.mimeType,
                isSpatial: isSpatial)
        case .refused(let message):
            errorMessage = message
        }
    }

    /// A file handed over on disk rather than in memory — the share
    /// extension's video, which can be larger than everything the extension
    /// is allowed to hold. Checked by its size on disk, copied file to file
    /// without its location and other personal metadata, and the copy read
    /// mapped, so its pages come from the file as the request is built and
    /// can be let go again under pressure, instead of all being copied in
    /// first.
    ///
    /// A picture goes the way of `add(data:)`, read mapped: its pages come
    /// from the file as they are needed and do not count against a share
    /// extension's memory the way bytes read in do — a ProRAW file is 75 MB.
    public func add(fileAt url: URL, filename: String, mimeType: String) async {
        guard !mimeType.hasPrefix("image/") else {
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else {
                errorMessage = String(
                    localized: "That upload didn't finish.", bundle: .module,
                    comment: "Upload failure")
                return
            }
            await add(data: data, filename: filename, mimeType: mimeType)
            return
        }
        guard canAddMore else { return }
        beginUpload()
        defer { endUpload() }

        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard admitsVideo(size: size, mimeType: mimeType) else { return }

        // The row appears now rather than once the copy is made: on a long
        // video the copy takes a moment, and is the first half of the bar.
        let ticket = progress.begin(filename)
        let cleaned: URL
        do {
            cleaned = try await preparer.removingPersonalMetadata(
                fromVideoAt: url, mimeType: mimeType
            ) { [progress] fraction in
                Task { @MainActor in progress.update(ticket, fraction: fraction / 2) }
            }
        } catch {
            progress.finish(ticket, failed: true)
            // Cancelled with the composer: there is no one to tell.
            if !Task.isCancelled {
                errorMessage = String(
                    localized: "That video couldn't be prepared.",
                    bundle: .module, comment: "Video export failure")
            }
            return
        }
        defer { try? FileManager.default.removeItem(at: cleaned) }

        guard let mapped = try? Data(contentsOf: cleaned, options: .alwaysMapped) else {
            progress.finish(ticket, failed: true)
            errorMessage = String(
                localized: "That upload didn't finish.", bundle: .module, comment: "Upload failure")
            return
        }
        await send(mapped, filename: filename, mimeType: mimeType, ticket: ticket)
    }

    /// A video in memory, written out so its metadata can come off the way a
    /// file's does.
    private func add(videoData data: Data, filename: String, mimeType: String) async {
        guard canAddMore else { return }
        let url = FileManager.default.temporaryDirectory
            .appending(
                path: "aloha-handover-\(UUID().uuidString).\((filename as NSString).pathExtension)")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try data.write(to: url)
        } catch {
            errorMessage = String(
                localized: "That upload didn't finish.", bundle: .module, comment: "Upload failure")
            return
        }
        await add(fileAt: url, filename: filename, mimeType: mimeType)
    }

    /// Whether a video passes the server's checks, saying why not when not.
    /// Nothing here converts a video; the trim sheet does that before.
    private func admitsVideo(size: Int, mimeType: String) -> Bool {
        switch UploadPreflight.check(fileSize: size, mimeType: mimeType, limits: limits) {
        case .ready:
            return true
        case .needsTranscode(_, let target):
            errorMessage = String(
                localized: "That file has to be \(target) for your server.",
                bundle: .module, comment: "Upload needs a conversion this app cannot do")
        case .tooLarge(let size, let limit, let isVideo):
            errorMessage = UploadPreflight.explanation(
                for: .tooLarge(size: size, limit: limit, isVideo: isVideo))
        case .unsupported(let mimeType):
            errorMessage = UploadPreflight.explanation(for: .unsupported(mimeType: mimeType))
        }
        return false
    }

    /// Uploads what has passed the checks, and attaches it.
    /// `ticket` is the progress row, when one was begun before the bytes
    /// were ready.
    private func send(
        _ payload: Data, filename name: String, mimeType type: String, ticket: UUID? = nil,
        isSpatial: Bool = false
    ) async {
        let ticket = ticket ?? progress.begin(name)
        if UploadActivityController.isWorthShowing(
            totalBytes: payload.count, containsVideo: type.hasPrefix("video/"))
        {
            UploadActivityController.shared.start(fileCount: progress.items.count)
        }

        do {
            // Cancellable from the Live Activity (`CancelUploadIntent`).
            let attachment = try await UploadActivityController.shared.cancellable {
                try await self.upload(data: payload, filename: name, mimeType: type)
            }
            attachments.append(attachment)
            if isSpatial { spatialIDs.insert(attachment.id) }
            rememberOriginal(payload, filename: name, mimeType: type, for: attachment.id)
            progress.finish(ticket)
            // A video the server is still transcoding comes back without a
            // URL; until it has one the post is not ready, and the activity
            // says so rather than "finished".
            if attachment.url == nil { awaitProcessing(attachment.id) }
            UploadActivityController.shared.update(progress, processing: processing.count)
            errorMessage = nil
        } catch {
            progress.finish(ticket, failed: true)
            // One failed file is not the end of the batch: the others are
            // still going up, and the activity follows the whole of it.
            UploadActivityController.shared.update(progress, processing: processing.count)
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "That upload didn't finish.", bundle: .module,
                    comment: "Upload failure")
        }
    }

    /// Attachments the server is still processing, by id.
    public private(set) var processing: Set<String> = []

    /// How often, and for how long, a processing attachment is asked after.
    /// Two minutes covers a phone video on a modest server; past that the
    /// post is still allowed to try, and the server has the last word.
    static let processingPollInterval: Duration = .seconds(3)
    static let processingPollLimit = 40

    private func awaitProcessing(_ id: String) {
        processing.insert(id)
        Task { [weak self] in
            for _ in 0..<Self.processingPollLimit {
                try? await Task.sleep(for: Self.processingPollInterval)
                guard let self, self.processing.contains(id) else { return }
                if let updated = try? await self.session.client.decode(
                    MediaAttachment.self, from: Endpoint.media.attachment(id)),
                    updated.url != nil
                {
                    self.finishProcessing(updated)
                    return
                }
            }
            self?.processing.remove(id)
        }
    }

    private func finishProcessing(_ attachment: MediaAttachment) {
        processing.remove(attachment.id)
        if let index = attachments.firstIndex(where: { $0.id == attachment.id }) {
            // The description may have been written while it processed.
            var updated = attachment
            updated.description = attachments[index].description ?? attachment.description
            attachments[index] = updated
        }
        UploadActivityController.shared.update(progress, processing: processing.count)
    }

    private func upload(
        data: Data, filename: String, mimeType: String, description: String? = nil
    ) async throws
        -> MediaAttachment
    {
        do {
            return try await session.client.decode(
                MediaAttachment.self,
                from: Endpoint.media.upload(
                    data: data, filename: filename, mimeType: mimeType,
                    description: description, v2: true))
        } catch APIError.notFound {
            // Modern clients POST v2 and only fall back to v1 on a 404.
            return try await session.client.decode(
                MediaAttachment.self,
                from: Endpoint.media.upload(
                    data: data, filename: filename, mimeType: mimeType,
                    description: description, v2: false))
        }
    }

    /// **Nextcloud extension.** A picture already on the Nextcloud never
    /// travels to the phone and back — on a 200 MB video over a mobile
    /// connection that is the difference between possible and not (docs/07 §6).
    public func addFromNextcloudFiles(path: String, description: String?) async {
        guard session.capabilities.mediaFromNextcloudFiles, canAddMore else { return }
        beginUpload()
        defer { endUpload() }

        let ticket = progress.begin((path as NSString).lastPathComponent)
        do {
            let attachment = try await session.client.decode(
                MediaAttachment.self,
                from: Endpoint.media.fromNextcloudFile(path: path, description: description))
            attachments.append(attachment)
            progress.finish(ticket)
        } catch APIError.unprocessable(let message) {
            progress.finish(ticket, failed: true)
            // A traversal, a folder, or a missing file all arrive as a 422.
            errorMessage =
                message.isEmpty
                ? String(
                    localized: "That file isn't in your Nextcloud files.",
                    bundle: .module, comment: "Nextcloud attach failure")
                : message
        } catch {
            progress.finish(ticket, failed: true)
            await session.handle(error)
            errorMessage = (error as? APIError)?.errorDescription
        }
    }

    public func updateDescription(_ description: String, for attachmentID: String) async {
        guard let index = place(of: attachmentID) else { return }
        let id = attachments[index].id
        // Kept here before the server answers: what was typed must not depend
        // on it, and a filter's new copy, replacing this one meanwhile, takes
        // the description it finds.
        attachments[index].description = description
        // Already on a post: the edit's `media_attributes` carries it.
        guard !attachedIDs.contains(id) else { return }
        do {
            var updated = try await session.client.decode(
                MediaAttachment.self,
                from: Endpoint.media.updateDescription(id, description: description))
            // Looked up again: anything may have been added, removed or
            // replaced while the server answered.
            guard let index = attachments.firstIndex(where: { $0.id == id }) else { return }
            // A newer description written meanwhile stands.
            if attachments[index].description != description {
                updated.description = attachments[index].description
            }
            attachments[index] = updated
        } catch {
            await session.handle(error)
        }
    }

    /// Where an attachment is now, by the id it had when somebody looked at
    /// it: a filter gives a picture a new id, and what was meant for the old
    /// one is meant for the picture. Nil once it was removed.
    ///
    /// Asked again after every wait on the network — an index found before
    /// one points at whatever has moved there since, or past the end.
    private func place(of attachmentID: String) -> Int? {
        var id = attachmentID
        while let next = replacedBy[id] { id = next }
        return attachments.firstIndex { $0.id == id }
    }

    /// The upload that took an attachment's place, by the old id.
    @ObservationIgnored private var replacedBy: [String: String] = [:]

    /// Whether this attachment went up as a spatial photo, both eyes intact.
    public func isSpatial(_ attachmentID: String) -> Bool {
        spatialIDs.contains(attachmentID)
    }

    public func remove(_ attachmentID: String) {
        attachments.removeAll { $0.id == attachmentID }
        spatialIDs.remove(attachmentID)
        processing.remove(attachmentID)
        forgetOriginal(attachmentID)
        filters[attachmentID] = nil
        #if canImport(CoreImage) && canImport(ImageIO) && !os(watchOS)
            filterRenders.removeValue(forKey: attachmentID)?.task.cancel()
        #endif
    }

    // MARK: - Adjustments

    /// Whether this attachment is a picture the filters can work on.
    public func canFilter(_ attachmentID: String) -> Bool {
        // A filter draws one picture: on a spatial photo it would keep one
        // eye and lose the other.
        #if canImport(CoreImage) && canImport(ImageIO) && !os(watchOS)
            originals[attachmentID] != nil && !spatialIDs.contains(attachmentID)
        #else
            false
        #endif
    }

    public func filter(for attachmentID: String) -> PhotoFilter {
        filters[attachmentID] ?? .none
    }

    /// Bakes an adjustment in and puts the new picture in the old one's place.
    ///
    /// The filtered copy is a second upload, because the first one is already
    /// on the server — there is no route that replaces the bytes behind a
    /// media id. The old attachment is simply dropped: an unattached upload is
    /// swept by the server's own media job.
    public func applyFilter(_ filter: PhotoFilter, to attachmentID: String) async {
        #if canImport(CoreImage) && canImport(ImageIO) && !os(watchOS)
            guard let index = place(of: attachmentID) else { return }
            // Whatever the sheet opened on, the picture as it is now.
            let attachmentID = attachments[index].id
            guard let original = originals[attachmentID] else { return }

            // A render still under way for this picture is superseded: it is
            // cancelled, and what is on the server is still what it started
            // from.
            let superseded = filterRenders.removeValue(forKey: attachmentID)
            superseded?.task.cancel()
            let previous = superseded?.previous ?? filters[attachmentID] ?? .none
            filters[attachmentID] = filter
            guard filter != previous else { return }
            // The new picture replaces the old one only once it is up; a post
            // made in between would carry the old one and orphan the new.
            beginUpload()
            defer { endUpload() }

            // Drawn off the main actor, from the file: a 48-megapixel
            // picture takes seconds and hundreds of megabytes, which used to
            // freeze the composer while it worked.
            let format = ImageFormat.target(for: limits) ?? .jpeg
            let render = Task {
                await Self.render(
                    filter, fileAt: original.url, mimeType: original.mimeType, format: format)
            }
            filterRenders[attachmentID] = FilterRender(task: render, previous: previous)
            let rendered = await withTaskCancellationHandler {
                await render.value
            } onCancel: {
                render.cancel()
            }
            // Superseded meanwhile: the newer choice does the upload.
            guard filterRenders[attachmentID]?.task == render else { return }
            filterRenders[attachmentID] = nil
            // Removed meanwhile, or the composer closed: nothing to replace.
            guard place(of: attachmentID) != nil else { return }
            guard !Task.isCancelled else {
                filters[attachmentID] = previous
                return
            }

            // "Original" needs no round trip when it is already what is up
            // there, and a redraw only happens for the rest.
            if let rendered {
                let name =
                    (original.filename as NSString).deletingPathExtension
                    + "." + rendered.fileExtension
                await replace(
                    attachmentID, with: rendered.data, filename: name,
                    mimeType: rendered.mimeType, filter: filter, previous: previous)
            } else if filter == .none, previous != .none,
                let data = await Self.contents(of: original.url)
            {
                await replace(
                    attachmentID, with: data, filename: original.filename,
                    mimeType: original.mimeType, filter: .none, previous: previous)
            }
        #endif
    }

    #if canImport(CoreImage) && canImport(ImageIO) && !os(watchOS)
        /// A filter render under way, and the filter that was up before it.
        private struct FilterRender {
            let task: Task<PhotoFilterRenderer.Rendered?, Never>
            let previous: PhotoFilter
        }

        @ObservationIgnored private var filterRenders: [String: FilterRender] = [:]

        @concurrent
        private static func render(
            _ filter: PhotoFilter, fileAt url: URL, mimeType: String, format: ImageFormat
        ) async -> PhotoFilterRenderer.Rendered? {
            PhotoFilterRenderer.apply(filter, toFileAt: url, mimeType: mimeType, format: format)
        }
    #endif

    /// The kept original, read mapped and off the main actor.
    @concurrent
    private static func contents(of url: URL) async -> Data? {
        try? Data(contentsOf: url, options: .alwaysMapped)
    }

    /// Uploads `data` and puts it in an attachment's place, with the
    /// description that attachment has by then. Putting the unfiltered
    /// picture back is its own upload for the same reason a filtered one is.
    private func replace(
        _ attachmentID: String, with data: Data, filename: String, mimeType: String,
        filter: PhotoFilter, previous: PhotoFilter
    ) async {
        /// The filter the picture is showing, under whichever id it has now;
        /// nil once it was removed.
        func shown() -> (id: String, filter: PhotoFilter)? {
            place(of: attachmentID).map { index in
                let id = attachments[index].id
                return (id, filters[id] ?? .none)
            }
        }
        do {
            var uploaded = try await upload(data: data, filename: filename, mimeType: mimeType)
            // Removed while it went up, or another filter chosen since, whose
            // own upload follows or is already there.
            guard let current = shown(), current.filter == filter,
                let index = place(of: attachmentID)
            else { return }
            let description = attachments[index].description ?? ""
            if !description.isEmpty { uploaded.description = description }
            carryOriginal(from: current.id, to: uploaded.id, filter: filter)
            if uploaded.id != current.id { replacedBy[current.id] = uploaded.id }
            attachments[index] = uploaded
            if !description.isEmpty {
                _ = try? await session.client.send(
                    Endpoint.media.updateDescription(uploaded.id, description: description))
            }
        } catch {
            if let current = shown(), current.filter == filter { filters[current.id] = previous }
            await session.handle(error)
            errorMessage =
                (error as? APIError)?.errorDescription
                ?? String(
                    localized: "That upload didn't finish.", bundle: .module,
                    comment: "Upload failure")
        }
    }

    private func rememberOriginal(
        _ data: Data, filename: String, mimeType: String, for attachmentID: String
    ) {
        guard mimeType.hasPrefix("image/") else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.originalPrefix)\(UUID().uuidString)")
        do {
            try data.write(to: url, options: .atomic)
            originals[attachmentID] = Original(
                url: url, filename: filename, mimeType: mimeType)
        } catch {
            // Without the original there are no filters for this picture, which
            // is a missing row in a toolbar rather than a failed upload.
            logger.debug("could not keep the original for filtering")
        }
    }

    private func carryOriginal(from old: String, to new: String, filter: PhotoFilter) {
        guard old != new else {
            filters[new] = filter
            return
        }
        originals[new] = originals[old]
        originals[old] = nil
        filters[old] = nil
        filters[new] = filter
    }

    private func forgetOriginal(_ attachmentID: String) {
        guard let original = originals.removeValue(forKey: attachmentID) else { return }
        try? FileManager.default.removeItem(at: original.url)
    }

    /// Lets go of every original, once the post they were kept for is made:
    /// nothing filters a picture that is already on a post.
    public func discardOriginals() {
        for id in originals.keys { forgetOriginal(id) }
    }

    nonisolated static let originalPrefix = "aloha-original-"

    /// Removes originals left over from a composer that never got to clean
    /// up — the app quit or was stopped with one open. A day is longer than
    /// anybody keeps a composer open, so nothing in use goes. Returns how
    /// many went.
    @discardableResult
    nonisolated static func sweepStaleOriginals(
        in directory: URL = FileManager.default.temporaryDirectory,
        olderThan age: TimeInterval = 86_400, now: Date = Date()
    ) -> Int {
        let manager = FileManager.default
        guard
            let entries = try? manager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return 0 }
        let cutoff = now.addingTimeInterval(-age)
        var removed = 0
        for url in entries where url.lastPathComponent.hasPrefix(originalPrefix) {
            let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            guard let modified, modified < cutoff else { continue }
            if (try? manager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// Adds an already-prepared file — what the trim sheet and the camera hand
    /// back, having done their own size check.
    ///
    /// A prepared video has been through the exporter, which left its
    /// metadata out already, so it goes up as it is.
    public func add(prepared: MediaPreparer.Prepared) async {
        guard prepared.mimeType.hasPrefix("video/") else {
            await add(
                data: prepared.data, filename: prepared.filename, mimeType: prepared.mimeType)
            return
        }
        guard canAddMore else { return }
        beginUpload()
        defer { endUpload() }
        guard admitsVideo(size: prepared.data.count, mimeType: prepared.mimeType) else { return }
        await send(prepared.data, filename: prepared.filename, mimeType: prepared.mimeType)
    }

    public func reset() {
        discardOriginals()
        attachments = []
        filters = [:]
        replacedBy = [:]
        spatialIDs = []
        progress.reset()
        errorMessage = nil
    }

    /// Uploads what still belongs to the post a redraft started from again,
    /// as files of the new post's own.
    ///
    /// A server gives a file to one post. Mastodon refuses one that is on a
    /// post already, and before 4.3 it posted without it and without a word;
    /// Nextcloud deletes a post's files with the post. Either way the
    /// pictures would be gone once the original is.
    ///
    /// `moved` names the new attachments by the old ids, also when it stopped
    /// on the way (`complete` is false then): trying again goes on from there.
    func copyFromPost(
        focalPoints: [String: CGPoint] = [:]
    ) async -> (moved: [String: String], complete: Bool) {
        var moved: [String: String] = [:]
        beginUpload()
        defer { endUpload() }
        for old in attachments where attachedIDs.contains(old.id) {
            guard let source = old.url ?? old.remoteURL else { return (moved, false) }
            do {
                let (file, type) = try await session.client.downloadMedia(source)
                defer { try? FileManager.default.removeItem(at: file) }
                guard let data = await Self.contents(of: file) else { return (moved, false) }
                let mimeType = Self.mimeType(answered: type, for: source, kind: old.type)
                // As it is by now: the person may have written another
                // description since the redraft opened.
                guard let description = place(of: old.id).map({ attachments[$0].description })
                else { continue }
                var copy = try await upload(
                    data: data,
                    filename: SaveToNextcloud.fileName(for: source, contentType: mimeType),
                    mimeType: mimeType, description: description)
                // Removed while it went up.
                guard let index = place(of: old.id) else { continue }
                copy.description = description ?? copy.description
                replacedBy[old.id] = copy.id
                attachedIDs.remove(old.id)
                attachments[index] = copy
                moved[old.id] = copy.id
                if copy.url == nil { awaitProcessing(copy.id) }

                let focus =
                    focalPoints[old.id]
                    ?? old.meta?.focus.map { CGPoint(x: $0.x, y: $0.y) }
                if let focus, focus != .zero {
                    // Which part a cropped preview shows is not worth
                    // stopping a post for.
                    _ = try? await session.client.send(
                        Endpoint.mediaExtra.updateFocus(
                            copy.id, x: focus.x, y: focus.y, description: description))
                }
            } catch {
                await session.handle(error)
                return (moved, false)
            }
        }
        // A video still being processed is refused as well.
        while !processing.isDisjoint(with: moved.values) {
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return (moved, false)
            }
        }
        return (moved, true)
    }

    /// What a file is: as the server serves it, or else by its name, or else
    /// the usual type of its kind.
    private static func mimeType(
        answered: String?, for source: URL, kind: AttachmentKind
    ) -> String {
        if let answered, answered.contains("/"), answered != "application/octet-stream" {
            return answered
        }
        if let type = UTType(filenameExtension: source.pathExtension)?.preferredMIMEType {
            return type
        }
        return switch kind {
        case .video, .gifv: "video/mp4"
        case .audio: "audio/mpeg"
        default: "image/jpeg"
        }
    }

    /// `attachedToPost` for media already on a post (an edit, a redraft): the
    /// server refuses `PUT /api/v1/media/{id}` for those, so their
    /// descriptions change here and travel with the post instead.
    ///
    /// Added to what is here, not put in its place: a reopened draft's
    /// uploads are looked up while the person may already be adding another,
    /// and that one stays, after them.
    public func restore(_ attachments: [MediaAttachment], attachedToPost: Bool = false) {
        let here = Set(self.attachments.map(\.id))
        self.attachments.insert(contentsOf: attachments.filter { !here.contains($0.id) }, at: 0)
        if attachedToPost { attachedIDs.formUnion(attachments.map(\.id)) }
    }
}
