// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaModels

/// `configuration.wellbeing.break_reminder_minutes`, the administrator's
/// break reminder, read the same way from either instance endpoint.
@Suite("Break reminder setting")
struct BreakReminderSettingTests {

    private func v2(_ configuration: String) throws -> InstanceDescription {
        let json = "{\"domain\":\"cloud.test\",\"configuration\":\(configuration)}"
        return InstanceDescription(
            v2: try AlohaJSON.decoder.decode(InstancePayload.V2.self, from: Data(json.utf8)))
    }

    private func v1(_ configuration: String) throws -> InstanceDescription {
        let json = "{\"uri\":\"cloud.test\",\"configuration\":\(configuration)}"
        return InstanceDescription(
            v1: try AlohaJSON.decoder.decode(InstancePayload.V1.self, from: Data(json.utf8)))
    }

    @Test("Both endpoints read the server's minutes")
    func readFromBothEndpoints() throws {
        let configuration = #"{"wellbeing":{"break_reminder_minutes":45}}"#
        #expect(try v2(configuration).breakReminderMinutes == 45)
        #expect(try v1(configuration).breakReminderMinutes == 45)
    }

    @Test("A server without the key gets the default of 30 minutes")
    func absentMeansDefault() throws {
        let instance = try v2(#"{"urls":{}}"#)
        #expect(instance.breakReminderMinutes == nil)
        let capabilities = ServerCapabilities(
            apiBase: URL(string: "https://m.test/")!,
            breakReminderMinutes: instance.breakReminderMinutes)
        #expect(capabilities.breakReminderLimit == 30)
    }

    @Test("Zero or less turns the reminder off")
    func zeroIsOff() {
        #expect(ServerCapabilities.breakReminderLimit(serverMinutes: 0) == nil)
        #expect(ServerCapabilities.breakReminderLimit(serverMinutes: -5) == nil)
        #expect(ServerCapabilities.breakReminderLimit(serverMinutes: 1) == 1)
        #expect(ServerCapabilities.breakReminderLimit(serverMinutes: 1440) == 1440)
    }

    @Test("A malformed block reads as absent and keeps the rest of the instance")
    func malformedBlock() throws {
        let instance = try v2(
            #"{"statuses":{"max_characters":5000},"wellbeing":{"break_reminder_minutes":true}}"#)
        #expect(instance.breakReminderMinutes == nil)
        #expect(instance.limits.maxStatusCharacters == 5000)

        let notAnObject = try v2(#"{"wellbeing":[]}"#)
        #expect(notAnObject.breakReminderMinutes == nil)

        let asText = try v2(#"{"wellbeing":{"break_reminder_minutes":"20"}}"#)
        #expect(asText.breakReminderMinutes == 20)
    }

    @Test("Capabilities stored before the setting existed still decode, with the default")
    func olderStoredCapabilities() throws {
        let stored = ServerCapabilities(apiBase: URL(string: "https://cloud.test/")!)
        var object = try #require(
            JSONSerialization.jsonObject(with: AlohaJSON.encoder.encode(stored))
                as? [String: Any])
        object.removeValue(forKey: "breakReminderMinutes")
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoded = try AlohaJSON.decoder.decode(ServerCapabilities.self, from: data)
        #expect(decoded.breakReminderMinutes == nil)
        #expect(decoded.breakReminderLimit == ServerCapabilities.defaultBreakReminderMinutes)
    }
}
