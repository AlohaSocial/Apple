// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import OSLog
import Testing

@testable import AlohaMedia

private struct TestImageCacheMetadata: Codable {
    let etag: String?
    let lastModified: String?
    let expiresAt: Date
    let isNoStore: Bool
}

@Suite("Image disk cache", .serialized)
struct ImageDiskCacheTests {

    private func scratchDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "ImageDiskCache-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func loader(in directory: URL, ceiling: Int) -> ImageLoader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CountingImageProtocol.self]
        return ImageLoader(
            session: URLSession(configuration: configuration), diskCeiling: ceiling,
            diskDirectory: directory)
    }

    private func files(in directory: URL) -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path())) ?? []
        return Set(names.filter { !$0.hasSuffix(".httpcache") })
    }

    private func modificationDate(_ file: URL) throws -> Date {
        let attributes = try FileManager.default.attributesOfItem(
            atPath: file.path(percentEncoded: false))
        return try #require(attributes[.modificationDate] as? Date)
    }

    private func setModificationDate(_ date: Date, of file: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date], ofItemAtPath: file.path(percentEncoded: false))
    }

    // MARK: - Location

    @Test("In an app group the cache lives in the group's purgeable caches")
    func groupLocation() {
        let group = URL(filePath: "/tmp/group.test", directoryHint: .isDirectory)
        let directory = ImageLoader.diskDirectory(inGroupContainer: group)
        #expect(directory.path().hasSuffix("/group.test/Library/Caches/ImageCache/"))
        #expect(
            ImageLoader.legacyDiskDirectory(inGroupContainer: group).path()
                .hasSuffix("/group.test/ImageCache/"))
    }

    @Test("The old cache at the group's root is deleted; the new one is left alone")
    func legacyRemoval() async throws {
        let group = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: group) }
        let legacy = ImageLoader.legacyDiskDirectory(inGroupContainer: group)
        let current = ImageLoader.diskDirectory(inGroupContainer: group)
        for directory in [legacy, current] {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: directory.appending(path: "picture"))
        }

        await ImageLoader.removeLegacyDiskDirectory(inGroupContainer: group)

        #expect(!FileManager.default.fileExists(atPath: legacy.path()))
        #expect(files(in: current) == ["picture"])
        // A second launch finds nothing to do.
        await ImageLoader.removeLegacyDiskDirectory(inGroupContainer: group)
        #expect(files(in: current) == ["picture"])
    }

    // MARK: - Keys

    @Test("A shared resource key includes the URL's SHA-256 in lowercase hex")
    func resourceKey() throws {
        let url = try #require(URL(string: "https://media.example/emoji/blobcat.png"))
        #expect(
            ImageLoader.resourceKey(url)
                == "shared-146380245cb3340be9beb4d667022dba88657597520c65609c6e3b3b4c73d866")
    }

    // MARK: - Eviction

    @Test("A write that takes the cache over its ceiling evicts the oldest files")
    func evictsOnWrite() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = CountingImageProtocol.png.count
        // Room for three and a half pictures.
        let loader = loader(in: directory, ceiling: size * 7 / 2)
        let urls = (0..<5).map {
            URL(string: "https://images.test/evict-\($0)-\(UUID().uuidString).png")!
        }

        for (index, url) in urls.enumerated() {
            _ = await loader.image(for: url, targetSize: CGSize(width: 32, height: 32))
            await loader.waitForDiskTrim()
            // Distinct dates, oldest first, whatever the file system's
            // timestamp resolution.
            let file = ImageLoader.diskURL(in: directory, resource: ImageLoader.resourceKey(url))
            try setModificationDate(Date.now.addingTimeInterval(Double(index - 10)), of: file)
        }

        let kept = files(in: directory)
        #expect(kept.count == 3)
        #expect(!kept.contains(ImageLoader.resourceKey(urls[0])))
        #expect(!kept.contains(ImageLoader.resourceKey(urls[1])))
        #expect(kept.contains(ImageLoader.resourceKey(urls[4])))
        #expect(await loader.currentDiskSize() <= size * 7 / 2)
    }

    @Test("A read renews a file's date, so eviction keeps what was used lately")
    func readsRenewTheOrder() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = CountingImageProtocol.png
        let urls = (0..<3).map {
            URL(string: "https://images.test/order-\($0)-\(UUID().uuidString).png")!
        }
        for (index, url) in urls.enumerated() {
            let file = ImageLoader.diskURL(in: directory, resource: ImageLoader.resourceKey(url))
            try png.write(to: file)
            let metadata = TestImageCacheMetadata(
                etag: nil, lastModified: nil, expiresAt: .distantFuture, isNoStore: false)
            try JSONEncoder().encode(metadata).write(to: file.appendingPathExtension("httpcache"))
            try setModificationDate(
                Date.now.addingTimeInterval(Double(index - 3) * 86_400), of: file)
        }
        // Room for two and a half: one has to go.
        let loader = loader(in: directory, ceiling: png.count * 5 / 2)

        // The oldest is drawn from disk, which makes it the newest.
        let image = await loader.image(for: urls[0], targetSize: CGSize(width: 32, height: 32))
        #expect(image != nil)
        #expect(CountingImageProtocol.requests(for: urls[0]) == 0)

        await loader.evictDiskCacheIfNeeded()

        let kept = files(in: directory)
        #expect(kept.contains(ImageLoader.resourceKey(urls[0])))
        #expect(!kept.contains(ImageLoader.resourceKey(urls[1])))
        #expect(kept.contains(ImageLoader.resourceKey(urls[2])))
    }

    @Test("A file read within the hour keeps its date")
    func touchIsThrottled() throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "picture")
        try Data([1]).write(to: file)
        let now = Date.now

        let recent = now.addingTimeInterval(-10 * 60)
        try setModificationDate(recent, of: file)
        ImageLoader.touch(file, now: now)
        #expect(abs(try modificationDate(file).timeIntervalSince(recent)) < 1)

        try setModificationDate(now.addingTimeInterval(-2 * 60 * 60), of: file)
        ImageLoader.touch(file, now: now)
        #expect(abs(try modificationDate(file).timeIntervalSince(now)) < 1)
    }

    @Test("A cache under its ceiling is left whole")
    func underCeilingKeepsEverything() async throws {
        let directory = scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0..<3 {
            try Data(repeating: 1, count: 100).write(to: directory.appending(path: "f\(index)"))
        }
        let remaining = await ImageLoader.trim(
            directory, ceiling: 1000, logger: Logger(subsystem: "test", category: "test"))
        #expect(remaining == 300)
        #expect(files(in: directory).count == 3)
    }
}

@Suite("Image fetch", .serialized)
struct ImageFetchTests {

    private func session(_ protocolClass: AnyClass) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolClass]
        return URLSession(configuration: configuration)
    }

    @Test("An error status gives no body")
    func errorStatus() async throws {
        let request = URLRequest(url: URL(string: "https://images.test/missing")!)
        let data = try await ImageLoader.fetch(request, session: session(NotFoundProtocol.self))
        #expect(data == nil)
    }

    @Test("A body in many chunks comes back whole and in order")
    func chunksInOrder() async throws {
        let request = URLRequest(url: URL(string: "https://images.test/chunks")!)
        let data = try await ImageLoader.fetch(request, session: session(CountingProtocol.self))
        #expect(data == CountingProtocol.body)
    }

    @Test("A cancelled fetch stops")
    func cancellation() async throws {
        let request = URLRequest(
            url: URL(string: "https://images.test/stall-\(UUID().uuidString)")!)
        let session = session(StallingProtocol.self)
        let task = Task { try await ImageLoader.fetch(request, session: session) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
    }
}

/// Answers 404 with a body.
final class NotFoundProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let response = HTTPURLResponse(
            url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: Data("not found".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Serves the bytes 0…255 over and over, a few at a time.
final class CountingProtocol: URLProtocol {
    static let body = Data((0..<4096).map { UInt8($0 % 256) })

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        var offset = 0
        while offset < Self.body.count {
            let end = min(offset + 37, Self.body.count)
            client?.urlProtocol(self, didLoad: Self.body.subdata(in: offset..<end))
            offset = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
