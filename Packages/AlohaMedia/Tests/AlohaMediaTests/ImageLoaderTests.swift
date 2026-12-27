// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import AlohaMedia

@Suite("Image loader sizes")
struct ImageLoaderSizeTests {

    @Test("A request is rounded up to the next pixel bucket at the screen's scale")
    func bucketsFollowScale() {
        let avatar = CGSize(width: 46, height: 46)
        #expect(ImageLoader.pixelBucket(for: avatar, scale: 2) == 96)
        #expect(ImageLoader.pixelBucket(for: avatar, scale: 3) == 192)
        // A 3× phone gets 3× pixels: the bucket is never below what is drawn.
        #expect(ImageLoader.pixelBucket(for: CGSize(width: 300, height: 200), scale: 3) == 1024)
    }

    @Test("Nothing is decoded for a size measured before layout")
    func zeroSizeIsNothing() {
        #expect(ImageLoader.pixelBucket(for: .zero, scale: 3) == nil)
        #expect(ImageLoader.pixelBucket(for: CGSize(width: 10, height: 10), scale: 0) == nil)
    }

    /// The point of the buckets: a prefetch that guessed a slightly different
    /// size than the row later measured still lands in the row's entry.
    @Test("A prefetch and a row a few points apart share one cache entry")
    func nearbySizesShareAKey() {
        let prefetched = ImageLoader.pixelBucket(for: CGSize(width: 300, height: 300), scale: 3)
        let measured = ImageLoader.pixelBucket(for: CGSize(width: 312, height: 280), scale: 3)
        #expect(prefetched == measured)
    }

    @Test("The same private image has a different cache key for each account")
    func privateImagesAreAccountScoped() {
        let url = URL(string: "https://cloud.example.test/media/private.png")!
        let first = UUID()
        let second = UUID()

        #expect(
            ImageLoader.resourceKey(url, accountID: first)
                != ImageLoader.resourceKey(url, accountID: second))
        #expect(
            ImageLoader.resourceKey(url, accountID: first)
                == ImageLoader.resourceKey(url, accountID: first))
    }

    @Test("Old URL-only disk entries are recognized for retirement")
    func legacyEntriesAreUnscoped() {
        #expect(ImageLoader.isLegacyUnscopedResource(String(repeating: "a", count: 64)))
        #expect(
            !ImageLoader.isLegacyUnscopedResource("shared-\(String(repeating: "a", count: 64))"))
        #expect(
            !ImageLoader.isLegacyUnscopedResource(
                "\(UUID().uuidString)-\(String(repeating: "a", count: 64))"))
        #expect(ImageLoader.isLegacyUnscopedResource("dm-picture"))
    }

    @Test("Beyond the table, sizes step by 512 pixels")
    func largeSizes() {
        #expect(ImageLoader.pixelBucket(for: CGSize(width: 1000, height: 800), scale: 3) == 3072)
    }
}

@Suite("Image loader session")
struct ImageLoaderSessionTests {
    @Test("Pictures are fetched without cookies, so none signs a request in")
    func noCookies() {
        let configuration = URLSessionConfiguration.imageLoading
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
    }
}

@Suite("Image loader loading", .serialized)
struct ImageLoaderLoadingTests {

    private func makeLoader() -> (ImageLoader, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ImageLoaderTests-\(UUID().uuidString)")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CountingImageProtocol.self]
        let loader = ImageLoader(
            session: URLSession(configuration: configuration), diskDirectory: directory)
        return (loader, directory)
    }

    @Test("Concurrent requests for one image and size make one network request")
    func concurrentRequestsCoalesce() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/coalesce-\(UUID().uuidString).png")!
        let size = CGSize(width: 40, height: 40)

        async let first = loader.image(for: url, targetSize: size, scale: 2)
        async let second = loader.image(for: url, targetSize: size, scale: 2)
        async let third = loader.image(for: url, targetSize: size, scale: 2)
        let results = await [first, second, third]

        #expect(results.allSatisfy { $0 != nil })
        #expect(CountingImageProtocol.requests(for: url) == 1)
    }

    @Test("Asking for a cached original never downloads one")
    func cachedOriginalStaysLocal() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/original-\(UUID().uuidString).png")!

        #expect(await loader.cachedOriginal(for: url) == nil)
        #expect(CountingImageProtocol.requests(for: url) == 0)

        let downloaded = try #require(await loader.original(for: url))
        #expect(await loader.cachedOriginal(for: url) == downloaded)
        #expect(CountingImageProtocol.requests(for: url) == 1)
    }

    @Test("A larger decode in memory answers a smaller request without a fetch")
    func largerDecodeServesSmaller() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/reuse-\(UUID().uuidString).png")!

        _ = await loader.image(for: url, targetSize: CGSize(width: 200, height: 200), scale: 2)
        let small = await loader.image(
            for: url, targetSize: CGSize(width: 40, height: 40), scale: 2)

        #expect(small != nil)
        #expect(CountingImageProtocol.requests(for: url) == 1)
    }

    @Test("Once in memory, an image is there without waiting")
    func memoryPeek() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/peek-\(UUID().uuidString).png")!
        let size = CGSize(width: 64, height: 64)

        #expect(loader.memoryImage(for: url, targetSize: size, scale: 2) == nil)
        _ = await loader.image(for: url, targetSize: size, scale: 2)
        #expect(loader.memoryImage(for: url, targetSize: size, scale: 2) != nil)
    }

    @Test("Removing one account leaves another account's copy of the same URL")
    func clearIsAccountScoped() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/account-scope-\(UUID().uuidString).png")!
        let first = UUID()
        let second = UUID()
        let size = CGSize(width: 64, height: 64)

        #expect(await loader.image(for: url, targetSize: size, accountID: first) != nil)
        #expect(await loader.image(for: url, targetSize: size, accountID: second) != nil)
        #expect(CountingImageProtocol.requests(for: url) == 2)
        #expect(loader.memoryImage(for: url, targetSize: size, accountID: first) != nil)
        #expect(loader.memoryImage(for: url, targetSize: size, accountID: second) != nil)

        let firstFile = ImageLoader.diskURL(
            in: directory, resource: ImageLoader.resourceKey(url, accountID: first))
        let secondFile = ImageLoader.diskURL(
            in: directory, resource: ImageLoader.resourceKey(url, accountID: second))
        #expect(FileManager.default.fileExists(atPath: firstFile.path()))
        #expect(FileManager.default.fileExists(atPath: secondFile.path()))

        await loader.clear(accountID: first)

        #expect(loader.memoryImage(for: url, targetSize: size, accountID: first) == nil)
        #expect(loader.memoryImage(for: url, targetSize: size, accountID: second) != nil)
        #expect(!FileManager.default.fileExists(atPath: firstFile.path()))
        #expect(FileManager.default.fileExists(atPath: secondFile.path()))
    }

    @Test("An expired account-scoped image revalidates with its ETag and accepts 304")
    func conditionalRevalidation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ImageLoaderETag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RevalidatingImageProtocol.self]
        let loader = ImageLoader(
            session: URLSession(configuration: configuration), diskDirectory: directory)
        let url = URL(string: "https://images.test/etag-\(UUID().uuidString).png")!
        let accountID = UUID()
        let size = CGSize(width: 64, height: 64)
        RevalidatingImageProtocol.reset(url)

        #expect(await loader.image(for: url, targetSize: size, accountID: accountID) != nil)
        #expect(await loader.image(for: url, targetSize: size, accountID: accountID) != nil)

        #expect(RevalidatingImageProtocol.requests(for: url) == 2)
        #expect(RevalidatingImageProtocol.validator(for: url, request: 2) == "\"v1\"")
    }

    @Test("A no-store image is returned without entering memory or disk caches")
    func noStoreIsNotCached() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ImageLoaderNoStore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoStoreImageProtocol.self]
        let loader = ImageLoader(
            session: URLSession(configuration: configuration), diskDirectory: directory)
        let url = URL(string: "https://images.test/no-store-\(UUID().uuidString).png")!
        let accountID = UUID()
        let size = CGSize(width: 64, height: 64)

        #expect(await loader.image(for: url, targetSize: size, accountID: accountID) != nil)

        let file = ImageLoader.diskURL(
            in: directory, resource: ImageLoader.resourceKey(url, accountID: accountID))
        #expect(loader.memoryImage(for: url, targetSize: size, accountID: accountID) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path()))
        #expect(
            !FileManager.default.fileExists(
                atPath: file.appendingPathExtension("httpcache").path()))
    }

    @Test("The decode is no larger than the bucket asked for")
    func decodeIsBounded() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/bounded-\(UUID().uuidString).png")!

        let image = await loader.image(
            for: url, targetSize: CGSize(width: 20, height: 20), scale: 2)
        let decoded = try #require(image)
        #expect(max(decoded.width, decoded.height) <= 64)
    }
}

/// Serves one 256×256 PNG for every request and counts requests per URL.
final class CountingImageProtocol: URLProtocol {
    private static let counts = Mutex<[URL: Int]>([:])

    static func requests(for url: URL) -> Int {
        counts.withLock { $0[url] ?? 0 }
    }

    static let png: Data = {
        let side = 256
        guard
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return Data() }
        context.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        guard let image = context.makeImage() else { return Data() }
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                output, UTType.png.identifier as CFString, 1, nil)
        else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return output as Data
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.counts.withLock { $0[url, default: 0] += 1 }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png"])
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Self.png)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class RevalidatingImageProtocol: URLProtocol {
    private struct RequestState: Sendable {
        var count = 0
        var validators: [String?] = []
    }

    private static let state = Mutex<[URL: RequestState]>([:])

    static func reset(_ url: URL) { state.withLock { $0[url] = RequestState() } }
    static func requests(for url: URL) -> Int { state.withLock { $0[url]?.count ?? 0 } }
    static func validator(for url: URL, request: Int) -> String? {
        state.withLock { $0[url]?.validators.dropFirst(request - 1).first ?? nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let requestNumber = Self.state.withLock { state -> Int in
            var entry = state[url] ?? RequestState()
            entry.count += 1
            entry.validators.append(request.value(forHTTPHeaderField: "If-None-Match"))
            state[url] = entry
            return entry.count
        }
        let isNotModified =
            requestNumber > 1
            && request.value(forHTTPHeaderField: "If-None-Match") == "\"v1\""
        let statusCode = isNotModified ? 304 : 200
        let headers = [
            "Content-Type": "image/png",
            "ETag": "\"v1\"",
            "Cache-Control": isNotModified ? "max-age=3600" : "max-age=0",
        ]
        guard
            let response = HTTPURLResponse(
                url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !isNotModified { client?.urlProtocol(self, didLoad: CountingImageProtocol.png) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class NoStoreImageProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
            let response = HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/png", "Cache-Control": "no-store"])
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: CountingImageProtocol.png)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
