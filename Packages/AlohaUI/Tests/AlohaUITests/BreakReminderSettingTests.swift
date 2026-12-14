// SPDX-License-Identifier: MIT
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation
import Testing

@testable import AlohaUI

/// Where an account's break reminder lives: on Aloha Social, the reader's
/// preference on the server; anywhere else, this device.
@Suite("Break reminder setting")
@MainActor
struct BreakReminderSettingTests {
    private static let social = "aloha-social"

    @Test("Aloha Social's preference is adopted on refresh")
    func readFromPreferences() async throws {
        let transport = ScriptedTransport { request in
            request.path.hasSuffix("api/v1/preferences")
                ? (200, #"{"wellbeing:break_reminder_minutes": 45}"#) : (404, "{}")
        }
        let session = try await makeSession(transport, software: Self.social)
        await session.refreshServerState()
        #expect(session.settings.breakReminderMinutes == 45)
        #expect(session.breakReminderIsOnServer == true)
        #expect(await transport.paths.contains { $0.hasSuffix("social/break_reminder") } == false)
    }

    @Test("Without the key, Aloha Social is asked on its own route")
    func readFromTheRoute() async throws {
        let transport = ScriptedTransport { request in
            request.path.hasSuffix("api/v1/social/break_reminder")
                ? (200, #"{"minutes": 0}"#) : (404, "{}")
        }
        let session = try await makeSession(transport, software: Self.social)
        await session.refreshBreakReminder(preferences: Preferences())
        #expect(session.settings.breakReminderMinutes == 0)
        #expect(session.breakReminderIsOnServer == true)
    }

    @Test("A change goes to the server as a PATCH of the minutes, and its answer is kept")
    func writesToTheServer() async throws {
        let transport = ScriptedTransport { request in
            request.method == "PATCH" ? (200, #"{"minutes": 45}"#) : (404, "{}")
        }
        let session = try await makeSession(transport, software: Self.social)
        session.breakReminderIsOnServer = true

        #expect(await session.setBreakReminderMinutes(45) == true)
        #expect(session.settings.breakReminderMinutes == 45)

        let sent = try #require(await transport.requests.last)
        #expect(sent.method == "PATCH")
        #expect(sent.path.hasSuffix("api/v1/social/break_reminder"))
        let body = try #require(
            JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect(body["minutes"] as? Int == 45)
        #expect(body.count == 1)
    }

    @Test("A change the server refuses is put back")
    func revertsOnRefusal() async throws {
        let transport = ScriptedTransport { _ in
            (422, #"{"error": "minutes must be between 0 and 1440"}"#)
        }
        let session = try await makeSession(transport, software: Self.social)
        session.breakReminderIsOnServer = true
        #expect(session.settings.breakReminderMinutes == 30)

        #expect(await session.setBreakReminderMinutes(90) == false)
        #expect(session.settings.breakReminderMinutes == 30)
    }

    @Test("An Aloha Social without the route keeps the choice on the device")
    func olderServerKeepsItLocal() async throws {
        let transport = ScriptedTransport { _ in (404, #"{"error": "Not found"}"#) }
        let session = try await makeSession(transport, software: Self.social)

        #expect(await session.setBreakReminderMinutes(60) == true)
        #expect(session.settings.breakReminderMinutes == 60)
        #expect(session.breakReminderIsOnServer == false)

        // Once known, nothing more is sent.
        let sentBefore = await transport.requests.count
        #expect(await session.setBreakReminderMinutes(15) == true)
        #expect(await transport.requests.count == sentBefore)
        #expect(session.settings.breakReminderMinutes == 15)
    }

    @Test("Any other server keeps it on the device, per account, from thirty minutes")
    func otherServersAreLocal() async throws {
        let transport = ScriptedTransport { _ in (404, "{}") }
        let mastodon = try await makeSession(transport, software: "mastodon")
        await mastodon.refreshBreakReminder(preferences: Preferences())
        #expect(mastodon.breakReminderIsOnServer == false)
        #expect(mastodon.settings.breakReminderMinutes == BreakReminderMinutes.defaultValue)

        #expect(await mastodon.setBreakReminderMinutes(120) == true)
        #expect(mastodon.settings.breakReminderMinutes == 120)
        #expect(await transport.requests.isEmpty)

        // Another account is untouched by it.
        let other = try await makeSession(transport, software: "mastodon")
        #expect(other.settings.breakReminderMinutes == BreakReminderMinutes.defaultValue)
    }

    @Test("The limit the clock uses follows the account's choice")
    func limitFollowsTheChoice() {
        #expect(BreakReminder.limit(forChosenMinutes: 45) == 45)
        #expect(BreakReminder.limit(forChosenMinutes: 0) == nil)
        #expect(BreakReminder.limit(forChosenMinutes: nil) == nil)
    }

    @Test("The picker offers the shared choices, and an off-list value as one more")
    func pickerChoices() {
        #expect(BreakReminderMinutes.choices(including: 30) == [0, 15, 30, 45, 60, 90, 120])
        #expect(BreakReminderMinutes.choices(including: 75) == [0, 15, 30, 45, 60, 75, 90, 120])
        #expect(
            BreakReminderMinutes.choices(including: 300) == [0, 15, 30, 45, 60, 90, 120, 300])
    }

    private func makeSession(
        _ transport: ScriptedTransport, software: String
    ) async throws -> AccountSession {
        let container = StoreContainer.make(inMemory: true)
        let accounts = AccountStore(modelContainer: container)
        let base = try #require(URL(string: "https://cloud.example.test/"))
        let snapshot = try await accounts.addAccount(
            instanceHost: "cloud.example.test", apiBase: base,
            account: Account(id: "1", username: "alice", acct: "alice"),
            capabilities: ServerCapabilities(apiBase: base, softwareName: software))
        return AccountSession(
            snapshot: snapshot, token: "test-token", transport: transport,
            timelines: TimelineStore(modelContainer: container),
            support: SupportStore(modelContainer: container), accounts: accounts)
    }
}

/// Answers every request from a script, and keeps what was asked.
private actor ScriptedTransport: HTTPTransport {
    struct Sent: Sendable {
        var method: String
        var path: String
        var body: Data
    }

    private let script: @Sendable (Sent) -> (Int, String)
    private(set) var requests: [Sent] = []

    var paths: [String] { requests.map(\.path) }

    init(script: @escaping @Sendable (Sent) -> (Int, String)) { self.script = script }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = try #require(request.url)
        let sent = Sent(
            method: request.httpMethod ?? "GET", path: url.path(),
            body: request.httpBody ?? Data())
        requests.append(sent)
        let (status, body) = script(sent)
        let response = try #require(
            HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]))
        return (Data(body.utf8), response)
    }

    nonisolated func removeCachedResponses() {}
}
