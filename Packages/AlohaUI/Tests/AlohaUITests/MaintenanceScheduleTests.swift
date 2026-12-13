// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaUI

/// When the app sweeps the store and the caches by itself, and the temporary
/// files a closed composer left behind that the sweep clears.
@Suite("Maintenance schedule")
struct MaintenanceScheduleTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A sweep that never ran is due")
    func neverRan() {
        #expect(MaintenanceSchedule.isDue(lastRun: nil, now: now))
    }

    @Test("A sweep holds for a day, and is due once the day is over")
    func holdsForADay() {
        let day = MaintenanceSchedule.interval
        #expect(!MaintenanceSchedule.isDue(lastRun: now, now: now))
        #expect(!MaintenanceSchedule.isDue(lastRun: now.addingTimeInterval(-day + 60), now: now))
        #expect(MaintenanceSchedule.isDue(lastRun: now.addingTimeInterval(-day), now: now))
        #expect(MaintenanceSchedule.isDue(lastRun: now.addingTimeInterval(-30 * day), now: now))
    }

    @Test("A last run in the future — a clock put back — does not hold the sweep off")
    func clockPutBack() {
        #expect(MaintenanceSchedule.isDue(lastRun: now.addingTimeInterval(3600), now: now))
    }

    @Test("The last run is remembered between launches")
    func lastRunPersists() throws {
        let suite = "aloha.maintenance.test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(MaintenanceSchedule.lastRun(in: defaults) == nil)
        MaintenanceSchedule.recordRun(at: now, in: defaults)
        #expect(MaintenanceSchedule.lastRun(in: defaults) == now)
        #expect(
            !MaintenanceSchedule.isDue(lastRun: MaintenanceSchedule.lastRun(in: defaults), now: now)
        )
    }

    @Test("Composer originals older than a day go; newer ones and other files stay")
    func staleOriginalsGo() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory
            .appending(path: "aloha-sweep-\(UUID().uuidString)")
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }

        func file(_ name: String, age: TimeInterval) throws -> URL {
            let url = directory.appending(path: name)
            try Data("x".utf8).write(to: url)
            try manager.setAttributes(
                [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
        let stale = try file("aloha-original-stale", age: 2 * 86_400)
        let fresh = try file("aloha-original-fresh", age: 600)
        let unrelated = try file("someone-elses-file", age: 30 * 86_400)

        let removed = ComposerUploader.sweepStaleOriginals(in: directory, now: now)

        #expect(removed == 1)
        #expect(!manager.fileExists(atPath: stale.path))
        #expect(manager.fileExists(atPath: fresh.path))
        #expect(manager.fileExists(atPath: unrelated.path))
    }
}
