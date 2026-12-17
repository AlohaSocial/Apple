// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import Foundation
import Testing

@testable import AlohaStore

/// A post as the server sends it, with one attachment of each kind in `kinds`.
private func post(
    _ id: String, kinds: [String] = ["video"], sensitive: Bool = false, spoiler: String = "",
    width: Int = 1920, height: Int = 1080, duration: Double = 600
) throws -> Status {
    let media = kinds.enumerated().map { index, kind in
        """
        {"id": "m\(id)-\(index)", "type": "\(kind)", "url": "https://example.test/\(id).mp4",
         "preview_url": "https://example.test/\(id)-\(index).jpg",
         "meta": {"original": {"width": \(width), "height": \(height), "duration": \(duration)}}}
        """
    }
    let json = """
        {
          "id": "\(id)",
          "created_at": "2026-10-16T12:00:00.000Z",
          "content": "<p>Clip</p>",
          "sensitive": \(sensitive),
          "spoiler_text": "\(spoiler)",
          "visibility": "public",
          "account": {"id": "1", "username": "alice", "acct": "alice", "display_name": "Alice"},
          "media_attachments": [\(media.joined(separator: ","))]
        }
        """
    return try AlohaJSON.decoder.decode(Status.self, from: Data(json.utf8))
}

private func mockClient(statusCount: Int = 200) -> APIClient {
    APIClient(
        accountID: UUID(), apiBase: URL(string: "https://cloud.example.test/")!,
        accessToken: "token",
        transport: MockAPIServer(
            configuration: .nextcloudSocialWithRewrite, statusCount: statusCount))
}

@Suite("TV video rules")
struct TVVideoRulesTests {
    @Test("Sensitive posts and posts behind a content warning are never shown")
    func hidesSensitive() throws {
        #expect(TVVideoRules.isShowable(try post("1")))
        #expect(!TVVideoRules.isShowable(try post("2", sensitive: true)))
        #expect(!TVVideoRules.isShowable(try post("3", spoiler: "Spoilers")))
        #expect(!TVVideoRules.isShowable(try post("4", kinds: ["image"])))
    }

    @Test("The video is found behind a photo, and its still is the one shown")
    func findsVideoAfterPhoto() throws {
        let status = try post("5", kinds: ["image", "video"])
        let video = try #require(TVVideoRules.video(of: status))
        #expect(video.type == .video)
        #expect(video.previewURL == URL(string: "https://example.test/5-1.jpg"))
    }

    @Test("Shorts keep only short clips")
    func shortsNarrowing() throws {
        let short = try post("6", width: 1080, height: 1920, duration: 20)
        let film = try post("7", duration: 3600)
        #expect(TVFeedSource.shorts.keeps(short))
        #expect(!TVFeedSource.shorts.keeps(film))
        #expect(TVFeedSource.everywhere.keeps(film))
    }
}

@Suite("TV feed paging")
struct TVFeedPagingTests {
    @Test("Each shelf asks the right route for video only")
    func endpoints() throws {
        let local = try #require(TVFeedSource.local.endpoint(for: .start))
        #expect(local.path == "api/v1/timelines/public/")
        #expect(local.query.contains(URLQueryItem(name: "local", value: "true")))
        #expect(local.query.contains(URLQueryItem(name: "only_video", value: "true")))

        let trending = try #require(TVFeedSource.trending.endpoint(for: .offset(40)))
        #expect(trending.path == "api/v1/trends/statuses")
        #expect(trending.query.contains(URLQueryItem(name: "offset", value: "40")))

        let older = try #require(TVFeedSource.following.endpoint(for: .olderThan("99")))
        #expect(older.path == "api/v1/timelines/home/")
        #expect(older.query.contains(URLQueryItem(name: "max_id", value: "99")))

        let tag = try #require(TVFeedSource.hashtag("Cats").endpoint(for: .start))
        #expect(tag.path == "api/v1/timelines/tag/cats")

        let person = try #require(TVFeedSource.account(id: "7").endpoint(for: .start))
        #expect(person.path == "api/v1/accounts/7/statuses")
        #expect(person.query.contains(URLQueryItem(name: "media_type", value: "video")))

        #expect(TVFeedSource.local.endpoint(for: .end) == nil)
    }

    @Test("The Link header wins; without one a full page goes on from its oldest post")
    func nextCursor() throws {
        let url = try #require(URL(string: "https://example.test/next"))
        #expect(
            TVFeedCursor.start.next(
                afterPageOf: 20, requested: 20, lastID: "5", link: LinkHeader(next: url),
                pagesByOffset: false) == .link(url))
        // A header without `next` is the last page, whatever its size.
        #expect(
            TVFeedCursor.start.next(
                afterPageOf: 20, requested: 20, lastID: "5", link: LinkHeader(previous: url),
                pagesByOffset: false) == .end)
        #expect(
            TVFeedCursor.start.next(
                afterPageOf: 20, requested: 20, lastID: "5", link: LinkHeader(),
                pagesByOffset: false) == .olderThan("5"))
        #expect(
            TVFeedCursor.start.next(
                afterPageOf: 7, requested: 20, lastID: "5", link: LinkHeader(),
                pagesByOffset: false) == .end)
        #expect(
            TVFeedCursor.offset(20).next(
                afterPageOf: 20, requested: 20, lastID: "5", link: LinkHeader(),
                pagesByOffset: true) == .offset(40))
    }

    @Test("A cursor that would fetch the same page again ends the feed")
    func noLoops() throws {
        let url = try #require(URL(string: "https://example.test/next"))
        #expect(
            TVFeedCursor.link(url).next(
                afterPageOf: 20, requested: 20, lastID: "5", link: LinkHeader(next: url),
                pagesByOffset: false) == .end)
        #expect(
            TVFeedCursor.olderThan("5").next(
                afterPageOf: 20, requested: 20, lastID: "5", link: LinkHeader(),
                pagesByOffset: false) == .end)
    }

    @Test("A shelf pages to the end without repeats, and keeps only what the TV may show")
    func pagesAgainstMock() async throws {
        let client = mockClient()
        var buffer = TVFeedBuffer()
        var pages = 0
        while buffer.hasMore, pages < 10 {
            buffer.append(
                try await TVFeedLoader.load(.everywhere, from: buffer.cursor, client: client))
            pages += 1
        }
        #expect(pages > 1)
        #expect(buffer.cursor == .end)
        #expect(buffer.items.allSatisfy(TVVideoRules.isShowable))
        let ids = buffer.items.map(\.displayed.id)
        #expect(Set(ids).count == ids.count)
        // 50 of the 200 fixtures are videos; 12 of those are sensitive or
        // carry a content warning.
        #expect(ids.count == 38)
    }

    @Test("Trends with no Link header and a short page end after one request")
    func trendingEnds() async throws {
        let page = try await TVFeedLoader.load(.trending, from: .start, client: mockClient())
        #expect(page.next == .end)
        #expect(page.statuses.allSatisfy(TVVideoRules.isShowable))
    }

    @Test("A revoked token reads as signed out; a cancelled request is no failure")
    func failures() {
        #expect(TVLoadFailure(APIError.unauthorised(message: nil)) == .signedOut)
        #expect(TVLoadFailure(APIError.server(status: 500, body: nil)) == .failed)
        #expect(TVLoadFailure(APIError.transport(URLError(.notConnectedToInternet))) == .failed)
        #expect(TVLoadFailure(CancellationError()) == nil)
        #expect(TVLoadFailure(APIError.transport(URLError(.cancelled))) == nil)
    }
}

@Suite("TV feed buffer")
struct TVFeedBufferTests {
    @Test("A boosted video already on the shelf is not added twice")
    func deduplicates() throws {
        var buffer = TVFeedBuffer()
        buffer.append(.init(statuses: [try post("1"), try post("2")], next: .olderThan("2")))
        buffer.append(.init(statuses: [try post("2"), try post("3")], next: .end))
        #expect(buffer.items.map(\.id) == ["1", "2", "3"])
        #expect(!buffer.hasMore)
    }

    @Test("The next page is due once focus is within reach of the end")
    func nearEnd() throws {
        var buffer = TVFeedBuffer()
        let statuses = try (1...10).map { try post(String($0)) }
        buffer.append(.init(statuses: statuses, next: .olderThan("10")))
        #expect(!buffer.isNearEnd("1"))
        #expect(buffer.isNearEnd("6"))
        #expect(buffer.isNearEnd("10"))

        buffer.replace(with: .init(statuses: statuses, next: .end))
        #expect(!buffer.isNearEnd("10"))
    }
}

@Suite("TV account removal")
struct TVAccountRemovalTests {
    @Test("Signing out forgets the account in the shared and the app's own stores")
    func removesEverywhere() throws {
        let sharedName = "aloha.tests.\(UUID().uuidString)"
        let legacyName = "aloha.tests.\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removePersistentDomain(forName: sharedName)
            UserDefaults.standard.removePersistentDomain(forName: legacyName)
        }
        let shared = try #require(UserDefaults(suiteName: sharedName))
        let legacy = try #require(UserDefaults(suiteName: legacyName))
        let credentials = CredentialStore(inMemory: true)
        let store = TVAccountStore(
            shared: shared, legacy: legacy, sharedCredentials: credentials,
            legacyCredentials: credentials)
        let account = TVAccount(
            id: UUID(), apiBase: try #require(URL(string: "https://example.test/")), token: "t")
        try store.save(account)
        legacy.set(account.id.uuidString, forKey: TVAccountStore.accountKey)
        legacy.set(account.apiBase, forKey: TVAccountStore.apiBaseKey)

        store.remove()
        #expect(store.load(adoptingLegacy: true) == nil)
        #expect(try credentials.token(for: account.id) == nil)
    }
}
