// SPDX-License-Identifier: MIT

import Foundation

/// When the store and the caches were last swept, and when they are due again.
///
/// The maintenance `BGProcessingTask` wants external power and runs when iOS
/// finds the moment, and the Mac has no such task at all. Left to it alone, a
/// Mac never swept and an iPhone rarely did, and the store and the image cache
/// only ever grew. So the app also sweeps by itself, at most once a day, a
/// while after it starts and on a long timer while it runs (docs/04 §4).
enum MaintenanceSchedule {
    /// How long a sweep holds. The cache grows by a day's reading at most in
    /// that time, which the budgeted pass catches up with.
    static let interval: TimeInterval = 86_400
    /// After launch, long enough for the first refresh to have landed:
    /// sweeping competes with it for the store.
    static let launchDelay: Duration = .seconds(60)
    /// How often a running app asks whether a sweep is due. Asking is one
    /// read of a date; only a due sweep does any work.
    static let checkInterval: Duration = .seconds(3600)
    /// A wait before a due sweep, so one found due as the app comes back to
    /// the front lets the refresh that coming back starts go first.
    static let settleDelay: Duration = .seconds(30)

    static let lastRunKey = "aloha.maintenance.lastRun"

    static func isDue(lastRun: Date?, now: Date) -> Bool {
        guard let lastRun else { return true }
        // A clock put back leaves a last run in the future, and waiting for
        // the clock to catch up could mean waiting for years.
        guard lastRun <= now else { return true }
        return now.timeIntervalSince(lastRun) >= interval
    }

    static func lastRun(in defaults: UserDefaults = .standard) -> Date? {
        defaults.object(forKey: lastRunKey) as? Date
    }

    static func recordRun(at date: Date, in defaults: UserDefaults = .standard) {
        defaults.set(date, forKey: lastRunKey)
    }
}
