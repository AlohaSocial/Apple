// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaModels

/// The reader's own break reminder: `wellbeing:break_reminder_minutes` in the
/// preferences, `{"minutes": N}` on its route, and what a value means.
@Suite("Break reminder setting")
struct BreakReminderSettingTests {
    private func preferences(_ json: String) throws -> Preferences {
        try AlohaJSON.decoder.decode(Preferences.self, from: Data(json.utf8))
    }

    @Test("The preference is read where Aloha Social sends it")
    func readFromPreferences() throws {
        let read = try preferences(
            #"{"posting:default:visibility":"unlisted","wellbeing:break_reminder_minutes":45}"#)
        #expect(read.breakReminderMinutes == 45)
        #expect(read.defaultVisibility == .unlisted)
        #expect(
            try preferences(#"{"wellbeing:break_reminder_minutes":0}"#).breakReminderMinutes == 0)
    }

    @Test("Absent on any other server, and a malformed value does not cost the rest")
    func absentOrMalformed() throws {
        #expect(try preferences(#"{"reading:learn":true}"#).breakReminderMinutes == nil)
        let malformed = try preferences(
            #"{"posting:default:sensitive":true,"wellbeing:break_reminder_minutes":true}"#)
        #expect(malformed.breakReminderMinutes == nil)
        #expect(malformed.defaultSensitive)
        let asText = try preferences(#"{"wellbeing:break_reminder_minutes":"20"}"#)
        #expect(asText.breakReminderMinutes == 20)
    }

    @Test("The route's answer decodes")
    func routeShape() throws {
        let decoded = try AlohaJSON.decoder.decode(
            BreakReminderSetting.self, from: Data(#"{"minutes":90}"#.utf8))
        #expect(decoded.minutes == 90)
    }

    @Test("Nothing chosen is thirty minutes; zero or less is off")
    func limits() {
        #expect(BreakReminderMinutes.limit(nil) == 30)
        #expect(BreakReminderMinutes.limit(0) == nil)
        #expect(BreakReminderMinutes.limit(-5) == nil)
        #expect(BreakReminderMinutes.limit(45) == 45)
    }

    @Test("The choices are the shared ones, with an off-list value added in order")
    func choices() {
        #expect(BreakReminderMinutes.choices == [0, 15, 30, 45, 60, 90, 120])
        #expect(BreakReminderMinutes.choices(including: 45) == BreakReminderMinutes.choices)
        #expect(BreakReminderMinutes.choices(including: 20) == [0, 15, 20, 30, 45, 60, 90, 120])
        #expect(BreakReminderMinutes.choices(including: 240).last == 240)
    }
}
