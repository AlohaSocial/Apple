// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import AlohaMedia

/// A flat PNG of `width`×`height` pixels.
private func png(width: Int, height: Int) throws -> Data {
    let context = try #require(
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
        CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

private func longestSide(of data: Data) throws -> Int {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return MediaPreparer.longestSide(of: source)
}

@Suite("Decode ceiling")
struct DecodeCeilingTests {

    @Test("Outside an extension, original quality keeps the picture's own size")
    func noCeiling() {
        #expect(
            MediaPreparer.decodeSize(quality: .original, longestSide: 8064, ceiling: nil) == 8064)
        #expect(MediaPreparer.decodeSize(quality: .original, longestSide: 0, ceiling: nil) == nil)
        #expect(MediaPreparer.decodeSize(quality: .high, longestSide: 8064, ceiling: nil) == 2048)
    }

    @Test("Under a ceiling, nothing is drawn larger than it")
    func ceiling() {
        // A 48-megapixel photo comes down to the ceiling…
        #expect(
            MediaPreparer.decodeSize(quality: .original, longestSide: 8064, ceiling: 4096) == 4096)
        // …a 12-megapixel one stays whole…
        #expect(
            MediaPreparer.decodeSize(quality: .original, longestSide: 4032, ceiling: 4096) == 4032)
        // …an unknown size is bounded anyway, and a smaller quality still wins.
        #expect(MediaPreparer.decodeSize(quality: .original, longestSide: 0, ceiling: 4096) == 4096)
        #expect(MediaPreparer.decodeSize(quality: .high, longestSide: 8064, ceiling: 4096) == 2048)
    }

    @Test("A whole decode under a ceiling needs a known size within it")
    func fullDecode() {
        #expect(MediaPreparer.allowsFullDecode(longestSide: 8064, ceiling: nil))
        #expect(MediaPreparer.allowsFullDecode(longestSide: 4032, ceiling: 4096))
        #expect(!MediaPreparer.allowsFullDecode(longestSide: 8064, ceiling: 4096))
        #expect(!MediaPreparer.allowsFullDecode(longestSide: 0, ceiling: 4096))
    }

    @Test("The app has no ceiling; the test runner is not an extension")
    func defaultCeiling() {
        #expect(MediaPreparer.defaultDecodeCeiling == nil)
        #expect(MediaPreparer().decodeCeiling == nil)
    }

    @Test("A conversion at original quality respects the ceiling")
    func conversionIsBounded() throws {
        let picture = try png(width: 600, height: 400)
        let bounded = try #require(
            MediaPreparer(decodeCeiling: 256).prepareImage(
                picture, filename: "a.png", quality: .original, format: .jpeg))
        #expect(try longestSide(of: bounded.data) == 256)

        let whole = try #require(
            MediaPreparer().prepareImage(
                picture, filename: "a.png", quality: .original, format: .jpeg))
        #expect(try longestSide(of: whole.data) == 600)
    }
}

@Suite("Image loader limits")
struct ImageLoaderLimitTests {

    @Test("A response that announces more than the cap is not read")
    func announcedLength() {
        #expect(ImageLoader.admits(expectedLength: -1))
        #expect(ImageLoader.admits(expectedLength: 2_000_000))
        #expect(ImageLoader.admits(expectedLength: Int64(ImageLoader.maximumResponseBytes)))
        #expect(!ImageLoader.admits(expectedLength: Int64(ImageLoader.maximumResponseBytes) + 1))
    }

    @Test("A picture is decoded whole only at a size that fits")
    func fullDecode() {
        #expect(ImageLoader.allowsFullDecode(width: 1024, height: 768, maxPixels: 256))
        #expect(ImageLoader.allowsFullDecode(width: 6000, height: 4000, maxPixels: 6144))
        #expect(!ImageLoader.allowsFullDecode(width: 8064, height: 6048, maxPixels: 256))
        #expect(!ImageLoader.allowsFullDecode(width: 0, height: 0, maxPixels: 256))
    }

    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OversizeProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test("A body over the cap is abandoned, announced or not")
    func runningCount() async throws {
        for announced in [true, false] {
            var request = URLRequest(url: URL(string: "https://images.test/big-\(announced)")!)
            request.setValue(announced ? "yes" : "no", forHTTPHeaderField: "X-Announce")
            let data = try await ImageLoader.fetch(request, session: session(), limit: 1000)
            #expect(data == nil)
        }
    }

    @Test("A body within the cap comes back whole")
    func withinCap() async throws {
        let request = URLRequest(url: URL(string: "https://images.test/small")!)
        let data = try await ImageLoader.fetch(request, session: session(), limit: 10_000)
        #expect(data?.count == OversizeProtocol.chunk.count * OversizeProtocol.chunks)
    }

    @Test("Callers outside the loader get the body within the default cap")
    func boundedForOthers() async {
        let request = URLRequest(url: URL(string: "https://images.test/widget")!)
        let data = await ImageLoader.boundedImageData(for: request, session: session())
        #expect(data?.count == OversizeProtocol.chunk.count * OversizeProtocol.chunks)
    }
}

@Suite("Image loader cancellation", .serialized)
struct ImageLoaderCancellationTests {

    private func makeLoader() -> (ImageLoader, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ImageLoaderCancel-\(UUID().uuidString)")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StallingProtocol.self]
        return (
            ImageLoader(
                session: URLSession(configuration: configuration), diskDirectory: directory),
            directory
        )
    }

    /// Waits up to two seconds for `condition`.
    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test("Cancelling the only prefetch stops its download")
    func cancelledPrefetchStops() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/stall-\(UUID().uuidString)")!
        let size = CGSize(width: 40, height: 40)

        await loader.prefetch([url], targetSize: size)
        #expect(await eventually { StallingProtocol.started(url) })
        await loader.cancelPrefetch([url], targetSize: size)

        #expect(await eventually { StallingProtocol.stopped(url) })
        #expect(await eventually { await !loader.isLoading(url, targetSize: size) })
    }

    @Test("A download another request still waits for keeps going")
    func sharedDownloadSurvives() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/shared-\(UUID().uuidString)")!
        let size = CGSize(width: 40, height: 40)

        await loader.prefetch([url], targetSize: size)
        #expect(await eventually { StallingProtocol.started(url) })
        // A row on screen asks for the same picture, and joins the download.
        let row = Task { await loader.image(for: url, targetSize: size) }
        try? await Task.sleep(for: .milliseconds(100))
        await loader.cancelPrefetch([url], targetSize: size)
        try? await Task.sleep(for: .milliseconds(100))

        #expect(!StallingProtocol.stopped(url))
        #expect(await loader.isLoading(url, targetSize: size))

        row.cancel()
        #expect(await eventually { StallingProtocol.stopped(url) })
    }

    @Test("Removing an account waits for and clears its in-flight image fetch")
    func accountRemovalWaitsForDownload() async throws {
        let (loader, directory) = makeLoader()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://images.test/account-removal-\(UUID().uuidString)")!
        let accountID = UUID()
        let size = CGSize(width: 40, height: 40)

        await loader.prefetch([url], targetSize: size, accountID: accountID)
        #expect(await eventually { StallingProtocol.started(url) })
        #expect(await loader.isLoading(url, targetSize: size, accountID: accountID))

        await loader.clear(accountID: accountID)

        let file = ImageLoader.diskURL(
            in: directory, resource: ImageLoader.resourceKey(url, accountID: accountID))
        #expect(await eventually { StallingProtocol.stopped(url) })
        #expect(await !loader.isLoading(url, targetSize: size, accountID: accountID))
        #expect(loader.memoryImage(for: url, targetSize: size, accountID: accountID) == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path()))
    }
}

/// Serves `chunks` × 400 bytes, with or without a Content-Length.
final class OversizeProtocol: URLProtocol {
    static let chunk = Data(repeating: 0xAB, count: 400)
    static let chunks = 5

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        var headers = ["Content-Type": "image/png"]
        if request.value(forHTTPHeaderField: "X-Announce") == "yes" {
            headers["Content-Length"] = "\(Self.chunk.count * Self.chunks)"
        }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        for _ in 0..<Self.chunks { client?.urlProtocol(self, didLoad: Self.chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Answers with headers and then nothing, until the request is stopped.
final class StallingProtocol: URLProtocol {
    private static let log = Mutex<(started: Set<URL>, stopped: Set<URL>)>(([], []))

    static func started(_ url: URL) -> Bool { log.withLock { $0.started.contains(url) } }
    static func stopped(_ url: URL) -> Bool { log.withLock { $0.stopped.contains(url) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.log.withLock { _ = $0.started.insert(url) }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png"])
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
    }

    override func stopLoading() {
        guard let url = request.url else { return }
        Self.log.withLock { _ = $0.stopped.insert(url) }
    }
}
