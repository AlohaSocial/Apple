// SPDX-License-Identifier: MIT

import AlohaNetwork
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import OSLog
import Synchronization
import UniformTypeIdentifiers

/// Two-tier image cache: memory by URL and decoded pixel size, disk in the app
/// group's caches with an LRU ceiling. Downsamples at decode time — a
/// full-size bitmap is never held for a list cell (docs/01 §3).
///
/// The actor only owns the bookkeeping: which decodes are in flight, which
/// sizes are in memory. Reading from disk, the network and the decode itself
/// run on the concurrent executor, so a screenful of rows decodes in parallel
/// instead of one image after another behind the actor.
public actor ImageLoader {
    public static let shared = ImageLoader()

    /// `nonisolated(unsafe)` so `memoryImage` can answer without a hop onto
    /// the actor: `NSCache` is thread-safe by contract, it is only not
    /// annotated `Sendable`.
    private nonisolated(unsafe) let memory = NSCache<NSString, CGImageBox>()
    private let session: URLSession
    private let diskDirectory: URL?
    private let diskCeiling: Int
    private var inFlight: [String: Flight] = [:]
    /// The pixel buckets decoded per resource, so a request can be served by
    /// a larger decode that is already in memory — the avatar a profile
    /// header decoded at 256 px serves the 120 px row without a second decode.
    private var decodedBuckets: [String: Set<Int>] = [:]
    private let logger = Logger(subsystem: "social.aloha.app", category: "images")

    /// What the disk cache holds, in bytes: measured once by the first trim,
    /// then kept up to date by every write, so a write can tell it went over
    /// the ceiling without listing the directory. Nil until measured.
    private var diskUsage: Int?
    /// The trim under way, if any, and what was written while it listed.
    private var trimTask: Task<Void, Never>?
    private var writtenDuringTrim = 0
    private var originals: [String: OriginalFlight] = [:]
    private var clearingAccounts = Set<UUID>()
    private var isClearing = false

    public init(
        session: URLSession = URLSession(configuration: .imageLoading),
        diskCeiling: Int = 512 * 1024 * 1024,
        diskDirectory: URL? = nil
    ) {
        self.session = session
        self.diskCeiling = diskCeiling
        memory.totalCostLimit = 96 * 1024 * 1024

        self.diskDirectory = diskDirectory ?? Self.defaultDiskDirectory()
        if let directory = self.diskDirectory {
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            if diskDirectory == nil {
                Task.detached(priority: .utility) {
                    await Self.removeUnscopedCacheEntries(in: directory)
                }
            }
        }
        if diskDirectory == nil, let group = Self.groupContainer() {
            Task.detached(priority: .background) {
                await Self.removeLegacyDiskDirectory(inGroupContainer: group)
            }
        }
    }

    /// One load under way, and who is still waiting for it. A load nobody
    /// waits for any more is cancelled; one another row still wants keeps
    /// going.
    private struct Flight {
        let task: Task<Loaded, Never>
        var waiters: Set<UUID>
    }

    private struct OriginalFlight {
        let id: UUID
        let task: Task<Int?, Never>
    }

    final class CGImageBox: NSObject, @unchecked Sendable {
        let image: CGImage
        let expiresAt: Date
        init(_ image: CGImage, expiresAt: Date) {
            self.image = image
            self.expiresAt = expiresAt
        }
    }

    // MARK: - Sizes

    /// The decode sizes, in pixels along the longer edge. A request is
    /// rounded **up** to one of these, so a row that measured 41 pt and the
    /// prefetch that guessed 40 pt share one decode, and nothing is ever
    /// drawn softer than the screen it is on.
    static let pixelBuckets = [32, 64, 96, 128, 192, 256, 384, 512, 768, 1024, 1536, 2048]

    /// The bucket a request lands in, or nil for a size nothing can be drawn
    /// at yet (a view measured before layout reports 0×0).
    static func pixelBucket(for targetSize: CGSize, scale: CGFloat) -> Int? {
        let points = max(targetSize.width, targetSize.height)
        guard points > 0, scale > 0, points.isFinite else { return nil }
        let pixels = Int((points * scale).rounded(.up))
        if let bucket = pixelBuckets.first(where: { $0 >= pixels }) { return bucket }
        // Beyond the table (a full-screen photo on a large display): whole
        // steps of 512, still shared by everything within one step.
        return ((pixels + 511) / 512) * 512
    }

    static func cacheKey(resource: String, bucket: Int) -> String {
        "\(resource)-\(bucket)"
    }

    private func mayLoad(_ accountID: UUID?) -> Bool {
        guard !isClearing else { return false }
        guard let accountID else { return true }
        return !clearingAccounts.contains(accountID)
    }

    // MARK: - Prefetching

    /// Warms the cache for rows about to arrive, and cancels what is no longer
    /// coming (docs/05 §3). Without this a scroll shows a blurhash for every
    /// row and then a pop, which is most of why a timeline feels slow.
    private var prefetching: [String: Task<Void, Never>] = [:]

    public func prefetch(
        _ urls: [URL], targetSize: CGSize, scale: CGFloat = 2, accountID: UUID? = nil
    ) {
        guard mayLoad(accountID), let bucket = Self.pixelBucket(for: targetSize, scale: scale)
        else { return }
        for url in urls {
            let resource = Self.resourceKey(url, accountID: accountID)
            let key = Self.cacheKey(resource: resource, bucket: bucket)
            guard cached(resource: resource, bucket: bucket) == nil,
                inFlight[key] == nil,
                prefetching[key] == nil
            else { continue }

            prefetching[key] = Task(priority: .utility) { [weak self] in
                _ = await self?.image(
                    for: url, targetSize: targetSize, scale: scale, accountID: accountID)
                await self?.finishPrefetch(key)
            }
        }
    }

    /// Called on a scroll-direction change: whatever was being fetched for rows
    /// now moving away is no longer worth the bandwidth.
    public func cancelPrefetch(
        _ urls: [URL], targetSize: CGSize, scale: CGFloat = 2, accountID: UUID? = nil
    ) {
        guard let bucket = Self.pixelBucket(for: targetSize, scale: scale) else { return }
        for url in urls {
            let key = Self.cacheKey(
                resource: Self.resourceKey(url, accountID: accountID), bucket: bucket)
            prefetching.removeValue(forKey: key)?.cancel()
        }
    }

    private func finishPrefetch(_ key: String) {
        prefetching.removeValue(forKey: key)
    }

    // MARK: - Loading

    /// The image for `url`, decoded for `targetSize` points at `scale`.
    ///
    /// Concurrent requests for the same resource and size share one load;
    /// a larger decode already in memory answers a smaller request.
    public func image(
        for url: URL, targetSize: CGSize, scale: CGFloat = 2, accountID: UUID? = nil
    ) async -> CGImage? {
        guard mayLoad(accountID), let bucket = Self.pixelBucket(for: targetSize, scale: scale)
        else { return nil }
        let resource = Self.resourceKey(url, accountID: accountID)
        let key = Self.cacheKey(resource: resource, bucket: bucket)

        if let cached = cached(resource: resource, bucket: bucket) { return cached }

        let waiter = UUID()
        let task: Task<Loaded, Never>
        if var flight = inFlight[key] {
            flight.waiters.insert(waiter)
            inFlight[key] = flight
            task = flight.task
        } else {
            let session = session
            let directory = diskDirectory
            let logger = logger
            // Off the actor from the start: it comes back only to count a
            // write, and does so here rather than through a waiter, so a
            // write is counted even when everyone stopped waiting for it.
            task = Task<Loaded, Never>(priority: .userInitiated) { @concurrent in
                let loaded = await Self.load(
                    url: url, pixels: bucket, resource: resource, session: session,
                    diskDirectory: directory, logger: logger)
                if loaded.written > 0 { await self.recordDiskWrite(loaded.written) }
                return loaded
            }
            inFlight[key] = Flight(task: task, waiters: [waiter])
        }

        // The load is a task of its own, shared by every request for this
        // size, so cancelling the caller — a prefetch for rows scrolled away
        // from — does not reach it by itself.
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.abandon(key, waiter: waiter) }
        }
        // The first waiter back files the result for everyone.
        if inFlight[key]?.task == task {
            inFlight[key] = nil
            if mayLoad(accountID), result.cacheable, let image = result.image {
                store(
                    image, resource: resource, bucket: bucket,
                    expiresAt: result.expiresAt)
            }
        }
        return mayLoad(accountID) ? result.image : nil
    }

    /// A waiter gave up. The download stops once nobody is left waiting.
    private func abandon(_ key: String, waiter: UUID) {
        guard var flight = inFlight[key], flight.waiters.remove(waiter) != nil else { return }
        if flight.waiters.isEmpty {
            flight.task.cancel()
            inFlight[key] = nil
        } else {
            inFlight[key] = flight
        }
    }

    /// Whether a load for this size is under way: for tests.
    func isLoading(
        _ url: URL, targetSize: CGSize, scale: CGFloat = 2, accountID: UUID? = nil
    ) -> Bool {
        guard let bucket = Self.pixelBucket(for: targetSize, scale: scale) else { return false }
        return inFlight[
            Self.cacheKey(resource: Self.resourceKey(url, accountID: accountID), bucket: bucket)
        ] != nil
    }

    /// What memory already holds for exactly this size, without waiting.
    ///
    /// A row scrolling back into view asks this first, so an image it showed
    /// a moment ago is there in its first frame instead of fading in again
    /// behind the placeholder.
    public nonisolated func memoryImage(
        for url: URL, targetSize: CGSize, scale: CGFloat = 2, accountID: UUID? = nil
    ) -> CGImage? {
        guard let bucket = Self.pixelBucket(for: targetSize, scale: scale) else { return nil }
        let key = Self.cacheKey(
            resource: Self.resourceKey(url, accountID: accountID), bucket: bucket)
        guard let hit = memory.object(forKey: key as NSString), hit.expiresAt > .now else {
            memory.removeObject(forKey: key as NSString)
            return nil
        }
        return hit.image
    }

    /// Exact bucket first, then the smallest larger decode still in memory.
    private func cached(resource: String, bucket: Int) -> CGImage? {
        let exact = Self.cacheKey(resource: resource, bucket: bucket)
        if let hit = memory.object(forKey: exact as NSString) {
            if hit.expiresAt > .now { return hit.image }
            memory.removeObject(forKey: exact as NSString)
            decodedBuckets[resource]?.remove(bucket)
        }
        guard let known = decodedBuckets[resource] else { return nil }
        for larger in known.sorted() where larger > bucket {
            let key = Self.cacheKey(resource: resource, bucket: larger)
            if let hit = memory.object(forKey: key as NSString) {
                if hit.expiresAt > .now { return hit.image }
                memory.removeObject(forKey: key as NSString)
                decodedBuckets[resource]?.remove(larger)
            }
        }
        return nil
    }

    private func store(_ image: CGImage, resource: String, bucket: Int, expiresAt: Date) {
        let cost = image.bytesPerRow * image.height
        let key = Self.cacheKey(resource: resource, bucket: bucket)
        memory.setObject(
            CGImageBox(image, expiresAt: expiresAt), forKey: key as NSString, cost: cost)
        decodedBuckets[resource, default: []].insert(bucket)
    }

    /// A decode, and how many bytes it added to the disk cache.
    private struct Loaded: Sendable {
        var image: CGImage?
        var written = 0
        var expiresAt = Date.distantFuture
        var cacheable = true
    }

    private struct CacheMetadata: Codable, Sendable {
        var etag: String?
        var lastModified: String?
        var expiresAt: Date
        var isNoStore: Bool
    }

    /// Disk, then network, then decode — all off the actor.
    @concurrent
    private static func load(
        url: URL, pixels: Int, resource: String, session: URLSession,
        diskDirectory: URL?, logger: Logger
    ) async -> Loaded {
        let file = diskDirectory.map { diskURL(in: $0, resource: resource) }
        let cachedData = file.flatMap { try? Data(contentsOf: $0) }
        let cachedMetadata = file.flatMap { readMetadata(for: $0) }
        let cachedImage = cachedData.flatMap { downsample($0, maxPixels: pixels) }
        if let cachedImage, let cachedMetadata, cachedMetadata.expiresAt > .now {
            if let file { touch(file) }
            return Loaded(image: cachedImage, expiresAt: cachedMetadata.expiresAt)
        }
        guard !Task.isCancelled else { return Loaded() }

        do {
            var request = URLRequest(url: url)
            request.setValue(
                "image/avif,image/webp,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 20
            if cachedImage != nil {
                if let etag = cachedMetadata?.etag {
                    request.setValue(etag, forHTTPHeaderField: "If-None-Match")
                }
                if let lastModified = cachedMetadata?.lastModified {
                    request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
                }
            }
            guard let response = try await fetchResponse(request, session: session) else {
                return stale(cachedImage)
            }

            if response.statusCode == 304 {
                guard let file, let cachedImage else { return Loaded() }
                let metadata = updatedMetadata(response, previous: cachedMetadata)
                guard !metadata.isNoStore else {
                    removeCachedFile(file)
                    return Loaded(
                        image: cachedImage, expiresAt: metadata.expiresAt, cacheable: false)
                }
                let written = writeMetadata(metadata, for: file)
                touch(file)
                return Loaded(
                    image: cachedImage, written: written, expiresAt: metadata.expiresAt)
            }

            guard (200..<300).contains(response.statusCode) else {
                if [401, 403, 404].contains(response.statusCode), let file {
                    removeCachedFile(file)
                    return Loaded()
                }
                return stale(cachedImage)
            }

            guard let image = downsample(response.data, maxPixels: pixels) else { return Loaded() }
            let metadata = updatedMetadata(response, previous: nil)
            let cacheable = !metadata.isNoStore
            guard cacheable else {
                if let file { removeCachedFile(file) }
                return Loaded(image: image, expiresAt: metadata.expiresAt, cacheable: false)
            }
            if let file, (try? response.data.write(to: file, options: .atomic)) != nil {
                let metadataBytes = writeMetadata(metadata, for: file)
                return Loaded(
                    image: image, written: response.data.count + metadataBytes,
                    expiresAt: metadata.expiresAt)
            }
            return Loaded(image: image, expiresAt: metadata.expiresAt)
        } catch {
            logger.debug(
                "image request failed for \(url.host() ?? "unknown", privacy: .public): \(error.localizedDescription, privacy: .public)"
            )
            return stale(cachedImage)
        }
    }

    private static func stale(_ image: CGImage?) -> Loaded {
        guard let image else { return Loaded() }
        return Loaded(image: image, expiresAt: .now.addingTimeInterval(300))
    }

    private static func updatedMetadata(
        _ response: BoundedImageResponse, previous: CacheMetadata?
    ) -> CacheMetadata {
        let directives = (response.headers["cache-control"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let maxAge = directives.first(where: { $0.hasPrefix("max-age=") })
            .flatMap { Int($0.dropFirst("max-age=".count)) }
        let lifetime = maxAge.map(TimeInterval.init) ?? 3_600
        return CacheMetadata(
            etag: response.headers["etag"] ?? previous?.etag,
            lastModified: response.headers["last-modified"] ?? previous?.lastModified,
            expiresAt: .now.addingTimeInterval(directives.contains("no-cache") ? 0 : lifetime),
            isNoStore: directives.contains("no-store"))
    }

    private static func readMetadata(for file: URL) -> CacheMetadata? {
        guard let data = try? Data(contentsOf: metadataURL(for: file)) else { return nil }
        return try? JSONDecoder().decode(CacheMetadata.self, from: data)
    }

    @discardableResult
    private static func writeMetadata(_ metadata: CacheMetadata, for file: URL) -> Int {
        guard let data = try? JSONEncoder().encode(metadata),
            (try? data.write(to: metadataURL(for: file), options: .atomic)) != nil
        else { return 0 }
        return data.count
    }

    private static func removeCachedFile(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: metadataURL(for: file))
    }

    // MARK: - Originals

    /// The file behind `url`, as the server sent it, on disk: from the cache
    /// when a picture was already drawn from it, downloaded otherwise.
    ///
    /// Nothing is decoded, so asking costs a download and no memory. The
    /// media viewer asks for the one picture on screen, to tell a spatial
    /// photo (`SpatialPhoto`) from a flat one and to hand it to Quick Look,
    /// which needs the file itself — both eyes are in the original, never
    /// in the preview.
    public func original(for url: URL, accountID: UUID? = nil) async -> URL? {
        guard mayLoad(accountID), let directory = diskDirectory else { return nil }
        if let cached = cachedOriginal(for: url, accountID: accountID) { return cached }
        let resource = Self.resourceKey(url, accountID: accountID)
        let file = Self.diskURL(in: directory, resource: resource)
        let flight: OriginalFlight
        if let loading = originals[resource] {
            flight = loading
        } else {
            let id = UUID()
            let session = session
            let task = Task { @concurrent in await Self.download(url, to: file, session: session) }
            flight = OriginalFlight(id: id, task: task)
            originals[resource] = flight
        }
        let written = await flight.task.value
        if originals[resource]?.id == flight.id { originals[resource] = nil }
        guard let written, mayLoad(accountID) else { return nil }
        recordDiskWrite(written)
        return file
    }

    /// The file behind `url` where the cache already has it. Never downloads.
    public func cachedOriginal(for url: URL, accountID: UUID? = nil) -> URL? {
        guard mayLoad(accountID), let directory = diskDirectory else { return nil }
        let file = Self.diskURL(
            in: directory, resource: Self.resourceKey(url, accountID: accountID))
        guard FileManager.default.fileExists(atPath: file.path()),
            let metadata = Self.readMetadata(for: file), metadata.expiresAt > .now,
            !metadata.isNoStore
        else { return nil }
        Self.touch(file)
        return file
    }

    /// Downloads `url` into `file`; the bytes written, or nil.
    @concurrent
    private static func download(_ url: URL, to file: URL, session: URLSession) async -> Int? {
        let cachedData = try? Data(contentsOf: file)
        let previous = readMetadata(for: file)
        var request = URLRequest(url: url)
        request.setValue("image/heic,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        if cachedData != nil, let etag = previous?.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if cachedData != nil, let lastModified = previous?.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        guard let response = try? await fetchResponse(request, session: session),
            !Task.isCancelled
        else { return nil }
        if response.statusCode == 304 {
            guard cachedData != nil, let previous else { return nil }
            let metadata = updatedMetadata(response, previous: previous)
            guard !metadata.isNoStore else {
                removeCachedFile(file)
                return nil
            }
            return writeMetadata(metadata, for: file)
        }
        guard (200..<300).contains(response.statusCode) else {
            if [401, 403, 404].contains(response.statusCode) { removeCachedFile(file) }
            return nil
        }
        let data = response.data
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0
        else { return nil }
        let metadata = updatedMetadata(response, previous: nil)
        guard !metadata.isNoStore, (try? data.write(to: file, options: .atomic)) != nil else {
            removeCachedFile(file)
            return nil
        }
        return data.count + writeMetadata(metadata, for: file)
    }

    // MARK: - Limits

    /// The most an image response may be: far above any picture a server
    /// stores (Mastodon's own ceiling is 16 MB), and far below what a
    /// misconfigured or hostile server could otherwise make the app hold —
    /// the response is read into memory whole.
    static let maximumResponseBytes = 25 * 1024 * 1024

    /// The longest side decoded whole when ImageIO cannot make a thumbnail.
    /// Past it the picture is not shown rather than decoded at full size.
    static let maximumFullDecodePixels = 4096

    /// Whether a response that says it is `expected` bytes long is worth
    /// starting to read. An unknown length (-1) is read, and counted.
    static func admits(
        expectedLength expected: Int64, limit: Int = maximumResponseBytes
    )
        -> Bool
    {
        expected <= Int64(limit)
    }

    /// Whether a picture of this size may be decoded whole for `maxPixels`.
    static func allowsFullDecode(width: Int, height: Int, maxPixels: Int) -> Bool {
        let longest = max(width, height)
        return longest > 0 && longest <= max(maxPixels, maximumFullDecodePixels)
    }

    /// The body of a successful image response, within the same limit the
    /// loader keeps to: for code outside the loader that fetches pictures
    /// itself, such as the widget snapshot. Nil for an error, a failed
    /// request or a body over the limit.
    public static func boundedImageData(
        for request: URLRequest, session: URLSession
    ) async -> Data? {
        (try? await fetch(request, session: session)) ?? nil
    }

    /// The body of a successful response, read no further than `limit`
    /// bytes: nil for an error status or a body over the limit, which is
    /// abandoned as soon as it says or shows itself to be.
    ///
    /// Read in the chunks the network delivers, through a delegate of the
    /// task's own. `AsyncBytes` hands the body over a byte at a time, which
    /// cost about ten times the CPU of the download itself.
    static func fetch(
        _ request: URLRequest, session: URLSession, limit: Int = maximumResponseBytes
    ) async throws -> Data? {
        guard let response = try await fetchResponse(request, session: session, limit: limit),
            (200..<300).contains(response.statusCode)
        else { return nil }
        return response.data
    }

    private static func fetchResponse(
        _ request: URLRequest, session: URLSession, limit: Int = maximumResponseBytes
    ) async throws -> BoundedImageResponse? {
        let reader = BoundedBodyReader(limit: limit)
        let task = session.dataTask(with: request)
        task.delegate = reader
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                reader.start(task, continuation: continuation)
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Decode straight to the size that will be drawn. This is the single
    /// biggest lever on memory in a scrolling list.
    static func downsample(_ data: Data, maxPixels: Int) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            return nil
        }

        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ] as CFDictionary

        if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options) {
            return thumbnail
        }
        // No thumbnail: the picture as stored, but only when its size says it
        // is not a 100-megapixel bitmap waiting to happen.
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard
            allowsFullDecode(
                width: properties?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                height: properties?[kCGImagePropertyPixelHeight] as? Int ?? 0,
                maxPixels: maxPixels)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, sourceOptions)
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    /// The SHA-256 of the URL in lowercase hex.
    ///
    /// Swift's Hashable seed intentionally changes for every process. A
    /// SHA-256 filename stays valid after the next app launch. Rows ask for
    /// this on every memory lookup, so it is spelled out from a table into
    /// one string rather than through 32 `String(format:)` calls.
    static func resourceKey(_ url: URL, accountID: UUID? = nil) -> String {
        let prefix = accountID.map { "\($0.uuidString)-" } ?? "shared-"
        var absolute = url.absoluteString
        let digest = absolute.withUTF8 { SHA256.hash(data: UnsafeRawBufferPointer($0)) }
        let hash = String(unsafeUninitializedCapacity: SHA256.byteCount * 2) { buffer in
            var index = 0
            for byte in digest {
                buffer[index] = hexDigits[Int(byte >> 4)]
                buffer[index + 1] = hexDigits[Int(byte & 0x0F)]
                index += 2
            }
            return index
        }
        return prefix + hash
    }

    // MARK: - Disk

    private static func groupContainer() -> URL? {
        guard AppGroup.isEnabled else { return nil }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppGroup.identifier)
    }

    /// The app group's caches when there is a group, so the widgets read
    /// what the app downloaded; the process's own caches otherwise.
    static func defaultDiskDirectory() -> URL? {
        if let group = groupContainer() { return diskDirectory(inGroupContainer: group) }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: "ImageCache", directoryHint: .isDirectory)
    }

    /// `Library/Caches` in the group container: the one folder there the
    /// system may empty when the device runs short of space, as it would the
    /// app's own caches. Everything in it can be downloaded again.
    static func diskDirectory(inGroupContainer group: URL) -> URL {
        group.appending(path: "Library/Caches/ImageCache", directoryHint: .isDirectory)
    }

    /// Where the cache lived before: the container's root, which the system
    /// never empties.
    static func legacyDiskDirectory(inGroupContainer group: URL) -> URL {
        group.appending(path: "ImageCache", directoryHint: .isDirectory)
    }

    /// Deletes the cache's old folder, once it is there. Its pictures are
    /// downloaded again as they are needed; moving up to 512 MB of them
    /// would cost more than that.
    @concurrent
    static func removeLegacyDiskDirectory(inGroupContainer group: URL) async {
        let legacy = legacyDiskDirectory(inGroupContainer: group)
        guard FileManager.default.fileExists(atPath: legacy.path()) else { return }
        try? FileManager.default.removeItem(at: legacy)
    }

    static func isLegacyUnscopedResource(_ name: String) -> Bool {
        let name = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
        if name.hasPrefix("shared-") {
            return !isResourceHash(String(name.dropFirst("shared-".count)))
        }
        let accountPrefixLength = UUID().uuidString.count
        let account = String(name.prefix(accountPrefixLength))
        guard UUID(uuidString: account) != nil,
            name.dropFirst(accountPrefixLength).first == "-",
            isResourceHash(String(name.dropFirst(accountPrefixLength + 1)))
        else { return true }
        return false
    }

    private static func isResourceHash(_ value: String) -> Bool {
        value.utf8.count == SHA256.byteCount * 2
            && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    @concurrent
    static func removeUnscopedCacheEntries(in directory: URL) async {
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
        else { return }
        for entry in entries where isLegacyUnscopedResource(entry.lastPathComponent) {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// What the disk cache already holds for `url`, decoded at `maxPixels`,
    /// and nothing from the network: a widget never downloads (docs/09 §8),
    /// but may show an avatar the app has already fetched. The file is read
    /// through ImageIO straight to the small size, so a large original costs
    /// a widget a thumbnail's memory, not the photograph's.
    public static func cachedImage(
        for url: URL, maxPixels: Int, accountID: UUID? = nil
    ) -> CGImage? {
        guard let directory = defaultDiskDirectory() else { return nil }
        let file = diskURL(in: directory, resource: resourceKey(url, accountID: accountID))
        guard let metadata = readMetadata(for: file), metadata.expiresAt > .now,
            !metadata.isNoStore
        else { return nil }
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, sourceOptions) else {
            return nil
        }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    static func diskURL(in directory: URL, resource: String) -> URL {
        // Hex only: nothing in the name needs escaping.
        directory.appending(path: resource, directoryHint: .notDirectory)
    }

    private static func metadataURL(for file: URL) -> URL {
        file.appendingPathExtension("httpcache")
    }

    // MARK: - Disk eviction

    /// How stale a file's date may get before a read renews it. A read
    /// marks the file as used by moving its modification date, because
    /// APFS does not reliably update the access date on reads; once an hour
    /// is enough for an order measured against a 512 MB ceiling, and keeps
    /// a row scrolled past many times from writing metadata each time.
    static let touchInterval: TimeInterval = 60 * 60

    /// Renews `file`'s modification date when it is older than
    /// `touchInterval`: the date the LRU eviction orders by.
    static func touch(_ file: URL, now: Date = .now) {
        // Asked of the file system each time: a URL's resource values are
        // cached on the URL and would go on reporting the old date.
        let path = file.path(percentEncoded: false)
        let manager = FileManager.default
        guard
            let modified = (try? manager.attributesOfItem(atPath: path))?[.modificationDate]
                as? Date,
            now.timeIntervalSince(modified) > touchInterval
        else { return }
        try? manager.setAttributes([.modificationDate: now], ofItemAtPath: path)
    }

    /// A file of `bytes` was written to the disk cache. Trims as soon as
    /// that takes the cache over its ceiling, and the first time, when what
    /// the cache holds is not known yet.
    private func recordDiskWrite(_ bytes: Int) {
        guard bytes > 0, !isClearing else { return }
        if trimTask != nil {
            writtenDuringTrim += bytes
            return
        }
        if let usage = diskUsage {
            diskUsage = usage + bytes
            guard usage + bytes > diskCeiling else { return }
        }
        startTrim()
    }

    private func startTrim() {
        guard let diskDirectory, trimTask == nil else { return }
        writtenDuringTrim = 0
        let ceiling = diskCeiling
        let logger = logger
        trimTask = Task(priority: .utility) {
            let remaining = await Self.trim(diskDirectory, ceiling: ceiling, logger: logger)
            // Writes that landed while the folder was listed may or may not
            // be in its total; counting them again only trims a little early.
            diskUsage = remaining + writtenDuringTrim
            writtenDuringTrim = 0
            trimTask = nil
        }
    }

    /// The share of the ceiling a trim goes down to, so a full cache is not
    /// trimmed again on the very next write.
    static let trimTarget = 0.9

    /// Deletes the least recently used files until the folder is back under
    /// `trimTarget` of `ceiling`; what it holds afterwards, in bytes.
    @concurrent
    static func trim(_ directory: URL, ceiling: Int, logger: Logger) async -> Int {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let manager = FileManager.default
        guard
            let entries = try? manager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys))
        else { return 0 }

        let files = entries.compactMap { url -> (url: URL, resource: URL, date: Date, size: Int)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            let resource = url.pathExtension == "httpcache" ? url.deletingPathExtension() : url
            return (
                url, resource, values.contentModificationDate ?? .distantPast,
                values.fileSize ?? 0
            )
        }
        var total = files.reduce(0) { $0 + $1.size }
        guard total > ceiling else { return total }

        let target = Int(Double(ceiling) * trimTarget)
        var groups: [URL: (date: Date, files: [(url: URL, size: Int)])] = [:]
        for file in files {
            var group = groups[file.resource] ?? (date: .distantPast, files: [])
            group.files.append((file.url, file.size))
            if file.url == file.resource || !manager.fileExists(atPath: file.resource.path()) {
                group.date = max(group.date, file.date)
            }
            groups[file.resource] = group
        }
        let ordered = groups.map { (date: $0.value.date, files: $0.value.files) }
            .sorted { $0.date < $1.date }
        for group in ordered where total > target {
            for file in group.files {
                guard (try? manager.removeItem(at: file.url)) != nil else { continue }
                total -= file.size
            }
        }
        logger.debug("image cache evicted to \(total, privacy: .public) bytes")
        return total
    }

    /// LRU eviction down to the ceiling, for the daily maintenance pass
    /// (`AppEnvironment.sweepCaches`). Writes trim on their own as they
    /// cross the ceiling; this catches a cache that grew in another process
    /// or under a larger ceiling.
    public func evictDiskCacheIfNeeded() async {
        startTrim()
        await trimTask?.value
    }

    /// Waits for a trim under way: for tests.
    func waitForDiskTrim() async {
        await trimTask?.value
    }

    public func clear() async {
        guard !isClearing else { return }
        isClearing = true
        memory.removeAllObjects()
        decodedBuckets.removeAll()
        let loads = inFlight.values.map(\.task)
        let prefetches = Array(prefetching.values)
        let originals = self.originals.values.map(\.task)
        for task in loads { task.cancel() }
        for task in prefetches { task.cancel() }
        for task in originals { task.cancel() }
        for task in loads { _ = await task.value }
        for task in originals { _ = await task.value }
        for task in prefetches { await task.value }
        trimTask?.cancel()
        await trimTask?.value
        inFlight.removeAll()
        prefetching.removeAll()
        self.originals.removeAll()
        trimTask = nil
        if let diskDirectory {
            try? FileManager.default.removeItem(at: diskDirectory)
            try? FileManager.default.createDirectory(
                at: diskDirectory, withIntermediateDirectories: true)
        }
        diskUsage = 0
        isClearing = false
    }

    public func clear(accountID: UUID) async {
        guard !isClearing, clearingAccounts.insert(accountID).inserted else { return }
        defer { _ = clearingAccounts.remove(accountID) }
        let prefix = "\(accountID.uuidString)-"
        let resources = decodedBuckets.keys.filter { $0.hasPrefix(prefix) }
        for resource in resources {
            let buckets = decodedBuckets.removeValue(forKey: resource) ?? []
            for bucket in buckets {
                memory.removeObject(
                    forKey: Self.cacheKey(resource: resource, bucket: bucket) as NSString)
            }
        }

        let loadKeys = inFlight.keys.filter { $0.hasPrefix(prefix) }
        let prefetchKeys = prefetching.keys.filter { $0.hasPrefix(prefix) }
        let originalKeys = originals.keys.filter { $0.hasPrefix(prefix) }
        let loads = loadKeys.compactMap { inFlight[$0]?.task }
        let prefetches = prefetchKeys.compactMap { prefetching[$0] }
        let originals = originalKeys.compactMap { self.originals[$0]?.task }
        for task in loads { task.cancel() }
        for task in prefetches { task.cancel() }
        for task in originals { task.cancel() }
        for task in loads { _ = await task.value }
        for task in originals { _ = await task.value }
        for task in prefetches { await task.value }
        for key in loadKeys { inFlight[key] = nil }
        for key in prefetchKeys { prefetching[key] = nil }
        for key in originalKeys { self.originals[key] = nil }

        if let diskDirectory,
            let files = try? FileManager.default.contentsOfDirectory(
                at: diskDirectory, includingPropertiesForKeys: nil)
        {
            for file in files where file.lastPathComponent.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: file)
            }
            // Previous releases stored URL-only filenames; their account
            // cannot be recovered, so retire those entries during migration.
            await Self.removeUnscopedCacheEntries(in: diskDirectory)
        }
        diskUsage = nil
    }

    public func currentDiskSize() async -> Int {
        guard let diskDirectory else { return 0 }
        let size = await Self.directorySize(diskDirectory)
        if trimTask == nil { diskUsage = size }
        return size
    }

    @concurrent
    private static func directorySize(_ directory: URL) async -> Int {
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.fileSizeKey])
        else { return 0 }
        return entries.reduce(0) { total, url in
            total + ((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }
}

private struct BoundedImageResponse: Sendable {
    let data: Data
    let statusCode: Int
    let headers: [String: String]
}

/// Collects one response body for `ImageLoader.fetch`, chunk by chunk, and
/// gives up as soon as the response says or shows it is over the limit.
private final class BoundedBodyReader: NSObject, URLSessionDataDelegate, Sendable {
    private struct Headers {
        let statusCode: Int
        let values: [String: String]
    }

    private struct State {
        var body = Data()
        var headers: Headers?
        var continuation: CheckedContinuation<BoundedImageResponse?, any Error>?
    }

    private let limit: Int
    private let state = Mutex(State())

    init(limit: Int) {
        self.limit = limit
    }

    func start(
        _ task: URLSessionDataTask,
        continuation: CheckedContinuation<BoundedImageResponse?, any Error>
    ) {
        state.withLock { $0.continuation = continuation }
        task.resume()
    }

    /// Answers the caller once; whatever the task says after that is late.
    private func finish(_ result: Result<BoundedImageResponse?, any Error>) {
        let continuation = state.withLock { state in
            defer {
                state.continuation = nil
                state.body = Data()
                state.headers = nil
            }
            return state.continuation
        }
        continuation?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            finish(.success(nil))
            completionHandler(.cancel)
            return
        }
        var values: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String { values[key.lowercased()] = String(describing: value) }
        }
        if http.statusCode == 304 || !(200..<300).contains(http.statusCode) {
            finish(
                .success(
                    BoundedImageResponse(
                        data: Data(), statusCode: http.statusCode, headers: values)))
            completionHandler(.cancel)
            return
        }
        guard ImageLoader.admits(expectedLength: response.expectedContentLength, limit: limit)
        else {
            finish(.success(nil))
            completionHandler(.cancel)
            return
        }
        state.withLock { $0.headers = Headers(statusCode: http.statusCode, values: values) }
        if response.expectedContentLength > 0 {
            let expected = Int(response.expectedContentLength)
            state.withLock { $0.body.reserveCapacity(expected) }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let isOver = state.withLock { state in
            guard state.continuation != nil else { return false }
            state.body.append(data)
            return state.body.count > limit
        }
        if isOver {
            finish(.success(nil))
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
    ) {
        if let error {
            finish(.failure(error))
        } else {
            let result = state.withLock { state -> BoundedImageResponse? in
                guard let headers = state.headers else { return nil }
                return BoundedImageResponse(
                    data: state.body, statusCode: headers.statusCode, headers: headers.values)
            }
            finish(.success(result))
        }
    }
}

extension URLSessionConfiguration {
    public static var imageLoading: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.cookieless
        configuration.waitsForConnectivity = true
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 0)
        configuration.httpMaximumConnectionsPerHost = 8
        configuration.timeoutIntervalForRequest = 20
        return configuration
    }
}
