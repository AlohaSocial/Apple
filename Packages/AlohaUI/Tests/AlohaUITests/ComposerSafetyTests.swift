// SPDX-License-Identifier: MIT

import AlohaMedia
import AlohaModels
import AlohaNetwork
import AlohaStore
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import AlohaUI

// What a composer must never do: lose what somebody wrote, or post it twice.

@Suite("Attachments move while the server answers")
@MainActor
struct AttachmentRaceTests {
    private func uploaded(
        _ count: Int
    ) async throws -> (ComposerUploader, AccountSession, ComposerServer) {
        let (session, server) = try await makeSession()
        let uploader = ComposerUploader(session: session)
        let jpeg = try picture()
        for index in 0..<count {
            await uploader.add(data: jpeg, filename: "\(index).jpg", mimeType: "image/jpeg")
        }
        #expect(uploader.attachments.map(\.id) == (0..<count).map { "media-\($0 + 1)" })
        return (uploader, session, server)
    }

    @Test("A description lands on its picture though one before it was removed")
    func descriptionFollowsPicture() async throws {
        let (uploader, _, server) = try await uploaded(3)
        await server.hold("PUT", "api/v1/media/media-2")
        let describing = Task { await uploader.updateDescription("A bay", for: "media-2") }
        await server.waitForHeld()
        uploader.remove("media-1")
        await server.release()
        await describing.value
        #expect(uploader.attachments.map(\.id) == ["media-2", "media-3"])
        #expect(uploader.attachments.map(\.description) == ["A bay", nil])
    }

    @Test("A picture removed while it is described stays removed")
    func removedStaysRemoved() async throws {
        for failure in [nil, offline] {
            let (uploader, _, server) = try await uploaded(1)
            if let failure { await server.fail("PUT", "api/v1/media/media-1", with: failure) }
            await server.hold("PUT", "api/v1/media/media-1")
            let describing = Task { await uploader.updateDescription("A bay", for: "media-1") }
            await server.waitForHeld()
            uploader.remove("media-1")
            await server.release()
            await describing.value
            #expect(uploader.attachments.isEmpty)
        }
    }

    #if canImport(CoreImage)
        @Test("A filter's picture takes the place of its own, with the newest description")
        func filterFollowsPicture() async throws {
            let (uploader, _, server) = try await uploaded(3)
            await server.hold("POST", "api/v2/media")
            let filtering = Task { await uploader.applyFilter(.mono, to: "media-2") }
            await server.waitForHeld()
            uploader.remove("media-1")
            await uploader.updateDescription("A bay", for: "media-2")
            await server.release()
            await filtering.value
            #expect(uploader.attachments.map(\.id) == ["media-4", "media-3"])
            #expect(uploader.attachments.first?.description == "A bay")
            #expect(uploader.filter(for: "media-4") == .mono)

            // A description still being written for the old one is not lost.
            await uploader.updateDescription("A grey bay", for: "media-2")
            #expect(uploader.attachments.first?.description == "A grey bay")
        }

        @Test("Removed while its filter goes up, a picture does not come back")
        func removedWhileFiltering() async throws {
            let (uploader, _, server) = try await uploaded(2)
            await server.hold("POST", "api/v2/media")
            let filtering = Task { await uploader.applyFilter(.mono, to: "media-2") }
            await server.waitForHeld()
            uploader.remove("media-2")
            await server.release()
            await filtering.value
            #expect(uploader.attachments.map(\.id) == ["media-1"])
        }

        @Test("Going back to the original follows its picture too")
        func originalFollowsPicture() async throws {
            let (uploader, _, server) = try await uploaded(2)
            await uploader.applyFilter(.mono, to: "media-2")
            #expect(uploader.attachments.map(\.id) == ["media-1", "media-3"])
            await server.hold("POST", "api/v2/media")
            let filtering = Task { await uploader.applyFilter(.none, to: "media-3") }
            await server.waitForHeld()
            uploader.remove("media-1")
            await server.release()
            await filtering.value
            #expect(uploader.attachments.map(\.id) == ["media-4"])
            #expect(uploader.filter(for: "media-4") == .none)
        }
    #endif

    @Test("A picture added while a draft's own are looked up is kept, after them")
    func restoreMerges() async throws {
        let (session, server) = try await makeSession()
        let model = ComposerModel(
            session: session,
            draft: DraftSnapshot(accountID: session.id, text: "Hi", uploadedMediaIDs: ["m1", "m2"]))
        await server.hold("GET", "api/v1/media/m1")
        let preparing = Task { await model.prepare() }
        await server.waitForHeld()
        await model.uploader.add(
            data: try picture(), filename: "new.jpg", mimeType: "image/jpeg")
        #expect(Set(model.draftSnapshot.uploadedMediaIDs) == ["m1", "m2", "media-1"])
        await server.release()
        await preparing.value
        #expect(model.attachments.map(\.id) == ["m1", "m2", "media-1"])
        OpenComposers.forget(model)
    }
}

// MARK: - Support

private let offline = APIError.transport(URLError(.notConnectedToInternet))

private func source(_ text: String, warning: String = "") throws -> StatusSource {
    try AlohaJSON.decoder.decode(
        StatusSource.self,
        from: JSONEncoder().encode(["id": "77", "text": text, "spoiler_text": warning]))
}

private func picture() throws -> Data {
    let context = try #require(
        CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
        CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

@MainActor
private func makeSession() async throws -> (AccountSession, ComposerServer) {
    let server = ComposerServer(MockAPIServer(configuration: .mastodon43, statusCount: 3))
    let container = StoreContainer.make(inMemory: true)
    let accounts = AccountStore(modelContainer: container)
    let base = try #require(URL(string: "https://cloud.example.test/"))
    let snapshot = try await accounts.addAccount(
        instanceHost: "cloud.example.test", apiBase: base,
        account: Account(id: "1", username: "alice", acct: "alice"),
        capabilities: .minimal(apiBase: base))
    let session = AccountSession(
        snapshot: snapshot, token: "test-token", transport: server,
        timelines: TimelineStore(modelContainer: container),
        support: SupportStore(modelContainer: container), accounts: accounts)
    return (session, server)
}

/// The mock server with its requests written down, any one of which can be
/// made to fail or held back while the composer goes on without it.
private actor ComposerServer: HTTPTransport {
    struct Request: Sendable {
        var route: String
        var fields: [URLQueryItem]
        var idempotencyKey: String?
        var failsFast: Bool

        func values(_ name: String) -> [String] {
            fields.filter { $0.name == name }.compactMap(\.value)
        }
        func value(_ name: String) -> String? { values(name).first }
    }

    private let server: MockAPIServer
    private(set) var requests: [Request] = []
    private var failures: [String: APIError] = [:]
    private var heldRoute: String?
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var uploads = 0

    init(_ server: MockAPIServer) { self.server = server }

    var posts: [Request] { requests.filter { $0.route == "POST api/v1/statuses" } }

    func first(_ method: String, _ path: String) -> Request? {
        requests.first { $0.route == "\(method) \(path)" }
    }

    func fail(_ method: String, _ path: String, with error: APIError) {
        failures["\(method) \(path)"] = error
    }

    func stopFailing() { failures = [:] }

    func hold(_ method: String, _ path: String) { heldRoute = "\(method) \(path)" }

    /// Returns once a held request has arrived.
    func waitForHeld() async {
        guard held.isEmpty else { return }
        await withCheckedContinuation { arrivals.append($0) }
    }

    func release() {
        heldRoute = nil
        for request in held { request.resume() }
        held = []
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await answer(request, failsFast: false)
    }

    func sendFailingFast(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await answer(request, failsFast: true)
    }

    private func answer(
        _ request: URLRequest, failsFast: Bool
    ) async throws -> (Data, HTTPURLResponse) {
        let path = request.url?.path().trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let route = "\(request.httpMethod ?? "GET") \(path)"
        requests.append(
            Request(
                route: route, fields: Self.fields(request.httpBody),
                idempotencyKey: request.value(forHTTPHeaderField: "Idempotency-Key"),
                failsFast: failsFast))
        if route == heldRoute {
            await withCheckedContinuation { continuation in
                held.append(continuation)
                for arrival in arrivals { arrival.resume() }
                arrivals = []
            }
        }
        if let failure = failures[route] { throw failure }

        // The mock server knows no uploads; each becomes a finished picture.
        if route == "POST api/v2/media" {
            uploads += 1
            return try media("media-\(uploads)", url: request.url)
        }
        if route.hasPrefix("GET api/v1/media/") {
            return try media(String(path.split(separator: "/").last ?? ""), url: request.url)
        }
        return try await server.send(request)
    }

    private func media(_ id: String, url: URL?) throws -> (Data, HTTPURLResponse) {
        let body = #"""
            {"id":"\#(id)","type":"image","url":"https://cloud.example.test/m.jpg",
            "preview_url":"https://cloud.example.test/m.jpg","remote_url":null,
            "description":null,"blurhash":null,"meta":{}}
            """#
        let response = try #require(
            url.flatMap {
                HTTPURLResponse(url: $0, statusCode: 200, httpVersion: nil, headerFields: nil)
            })
        return (Data(body.utf8), response)
    }

    private static func fields(_ body: Data?) -> [URLQueryItem] {
        guard let body, let string = String(data: body, encoding: .utf8) else { return [] }
        var components = URLComponents()
        guard !string.contains("\r\n") else { return [] }
        components.percentEncodedQuery = string.replacingOccurrences(of: "+", with: "%20")
        return components.queryItems ?? []
    }
}
