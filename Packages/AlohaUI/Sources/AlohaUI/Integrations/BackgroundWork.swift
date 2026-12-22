// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation
import OSLog

#if canImport(BackgroundTasks)
    import BackgroundTasks
#endif
#if os(iOS) || os(visionOS)
    import UIKit
#endif

/// `BGAppRefreshTask` and `BGProcessingTask` registration (docs/08 §4).
public enum BackgroundWork {
    public static let refreshIdentifier = "social.aloha.app.refresh"
    public static let maintenanceIdentifier = "social.aloha.app.maintenance"

    /// A hard budget. The expiration handler cancels in-flight work and saves
    /// what it has rather than being killed mid-write.
    public static let refreshBudget: TimeInterval = 25

    /// `nonisolated`: `Logger` is `Sendable`, and the expiration handlers use it
    /// from whatever queue the scheduler calls them on.
    private nonisolated static let logger = Logger(
        subsystem: "social.aloha.app", category: "background")

    /// The launch handlers run on the main queue (`using: .main`): they are
    /// main-actor code, and on the scheduler's own background queue Swift 6
    /// stops the app at the first isolation check.
    @MainActor
    public static func register(environment: AppEnvironment) {
        #if os(iOS) || os(visionOS)
            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: refreshIdentifier, using: .main
            ) { task in
                guard let task = task as? BGAppRefreshTask else { return }
                handleRefresh(task, environment: environment)
            }

            BGTaskScheduler.shared.register(
                forTaskWithIdentifier: maintenanceIdentifier, using: .main
            ) { task in
                guard let task = task as? BGProcessingTask else { return }
                handleMaintenance(task, environment: environment)
            }
        #endif
    }

    @MainActor
    public static func scheduleRefresh(after interval: TimeInterval = 900) {
        #if os(iOS) || os(visionOS)
            let request = BGAppRefreshTaskRequest(identifier: refreshIdentifier)
            request.earliestBeginDate = Date().addingTimeInterval(interval)
            // `submitTaskRequest` rather than the deprecated `submit`: it is
            // the one that reports every refusal, and a refusal here is worth
            // a line in the log rather than a silent dead chain.
            Task { @MainActor in await submit(request) }
        #endif
    }

    /// Asks the system for the maintenance task. iOS runs it when it finds
    /// the moment, which on a phone that is rarely on a charger can be
    /// seldom; the Mac has none. `AppEnvironment.startMaintenance` sweeps
    /// besides, once a day, so neither is left to grow.
    @MainActor
    public static func scheduleMaintenance() {
        #if os(iOS) || os(visionOS)
            let request = BGProcessingTaskRequest(identifier: maintenanceIdentifier)
            // Sweeping and image eviction are not worth a person's battery.
            request.requiresExternalPower = true
            request.requiresNetworkConnectivity = false
            request.earliestBeginDate = Date().addingTimeInterval(3600 * 6)
            Task { @MainActor in await submit(request) }
        #endif
    }

    /// Runs `work` holding the time iOS grants an app that leaves the front,
    /// so a write to the shared store under way when the person switches away
    /// finishes instead of being suspended halfway: an app suspended while it
    /// holds a lock on a file in the app group is killed for it (0xdead10cc).
    /// A sweep is budgeted to end well within that time and a page is written
    /// in an instant; past it, the grant is handed back as the system asks.
    @MainActor
    static func finishingInBackground<Value>(
        _ name: String, _ work: @MainActor () async throws -> Value
    ) async rethrows -> Value {
        let release = holdProcess(name)
        defer { release() }
        return try await work()
    }

    /// Asks the system to let the process run, and returns what gives that
    /// back. A test puts its own here.
    @TaskLocal static var holdProcess:
        @MainActor @Sendable (_ name: String) -> (@MainActor () -> Void) = {
            systemHold($0)
        }

    @MainActor
    private static func systemHold(_ name: String) -> (@MainActor () -> Void) {
        #if os(iOS) || os(visionOS)
            // An extension has no application to ask.
            guard Bundle.main.bundleURL.pathExtension == "app" else { return {} }
            let grant = BackgroundGrant()
            grant.identifier = UIApplication.shared.beginBackgroundTask(withName: name) {
                grant.end()
            }
            return { grant.end() }
        #else
            return {}
        #endif
    }

    #if os(iOS) || os(visionOS)
        @MainActor
        private final class BackgroundGrant {
            var identifier = UIBackgroundTaskIdentifier.invalid

            func end() {
                guard identifier != .invalid else { return }
                UIApplication.shared.endBackgroundTask(identifier)
                identifier = .invalid
            }
        }

        /// `@MainActor` so the request never leaves the actor it was built on:
        /// `BGTaskRequest` is not `Sendable`, and handing one to a detached
        /// task is a data race the compiler is right to refuse.
        @MainActor
        private static func submit(_ request: BGTaskRequest) async {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                // Not fatal: the app still refreshes when it is opened. Worth
                // saying, because a simulator and an unentitled build both
                // refuse here and the silence used to look like success.
                logger.notice(
                    "background task not scheduled: \(String(describing: error), privacy: .public)")
            }
        }
    #endif

    #if os(iOS) || os(visionOS)
        @MainActor
        private static func handleRefresh(_ task: BGAppRefreshTask, environment: AppEnvironment) {
            // Re-submitted at the end of every run, so the chain never breaks.
            scheduleRefresh()

            let work = Task {
                _ = await environment.performBackgroundRefresh()
                // The one reload of the whole run, now that everything the
                // widgets read is written.
                WidgetReloader.reloadAll()
                task.setTaskCompleted(success: true)
            }

            task.expirationHandler = { @Sendable in
                // On whatever queue the scheduler picks; cancelling and logging
                // are safe from any of them.
                logger.notice("background refresh expired; cancelling in flight work")
                work.cancel()
            }
        }

        @MainActor
        private static func handleMaintenance(
            _ task: BGProcessingTask, environment: AppEnvironment
        ) {
            scheduleMaintenance()

            let work = Task {
                await environment.sweepCaches()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { @Sendable in work.cancel() }
        }
    #endif
}

#if canImport(WidgetKit)
    import WidgetKit
#endif

public enum WidgetReloader {
    public static func reloadAll() {
        #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    /// One widget, after the app wrote what only that one reads.
    public static func reload(kind: String) {
        #if canImport(WidgetKit)
            WidgetCenter.shared.reloadTimelines(ofKind: kind)
        #endif
    }
}
