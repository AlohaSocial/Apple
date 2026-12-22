// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation

// The settings Aloha Social keeps on the server as well as here. The server is
// the truth: it applies them to every answer it gives (hidden counts arrive as
// zeros) and to every notification it delivers, on every device. So they are
// read from it whenever the session refreshes, and written to it whenever the
// reader changes one here.

extension AccountSession {
    /// Asks the server whether For you learns from this reader right now:
    /// `reading:learn` in the preferences where the server has it, the
    /// interests settings otherwise. A server that does not answer counts as
    /// not learning.
    func refreshReadingLearning(preferences: Preferences?) async {
        if let learns = preferences?.learnsFromReading {
            adoptReadingLearning(learns)
            return
        }
        let state = try? await client.decode(InterestsState.self, from: Endpoint.interests.state)
        adoptReadingLearning(state?.settings.isLearning ?? false)
    }

    /// Takes the server's answer about learning. Turning it off drops this
    /// account's collector, and everything it had not sent yet.
    func adoptReadingLearning(_ learns: Bool) {
        guard learns != learnsFromReading else { return }
        learnsFromReading = learns
        if !learns { ReadingSignals.forget(id) }
    }

    /// Reads the server's counts and notification delivery into this
    /// account's settings. A server that does not answer leaves them alone.
    func adoptServerReaderSettings() async {
        if let counts = try? await client.decode(HideSetting.self, from: .readerSettings.counts) {
            // Hidden counts arrive as 0 on every post (`HideCountsMiddleware`),
            // and a row of zeros says something false. Showing no numbers is
            // what the server's own setting means.
            if settings.showPopularityCounts == counts.hide {
                await updateSettings { $0.showPopularityCounts = !counts.hide }
            }
        }
        if let delivery = try? await client.decode(
            NotificationDeliverySettings.self, from: .readerSettings.notificationDelivery)
        {
            serverNotificationDelivery = delivery
            var adopted = settings
            adopted.adopt(delivery)
            if adopted != settings {
                await updateSettings { $0.adopt(delivery) }
            }
        }
    }

    /// "Show numbers", here and on the server. Changed here first so the
    /// switch answers at once; put back if the server refuses, because a
    /// switch that says on while every count arrives as 0 is worse than one
    /// that did not move.
    public func setShowsCounts(_ shows: Bool) async {
        let previous = settings.showPopularityCounts
        await updateSettings { $0.showPopularityCounts = shows }
        guard capabilities.isNextcloudSocial else { return }
        do {
            let answer = try await client.decode(
                HideSetting.self, from: .readerSettings.setCounts(hide: !shows))
            if answer.hide == shows {
                await updateSettings { $0.showPopularityCounts = !answer.hide }
            }
        } catch {
            await updateSettings { $0.showPopularityCounts = previous }
            await handle(error)
        }
    }

    /// Where the break reminder's minutes come from. Preferences that carry
    /// `wellbeing:break_reminder_minutes` have already been adopted into the
    /// settings; an Aloha Social whose preferences did not say is asked on its
    /// own route. A 404 there, or any other server, keeps the choice on this
    /// device (docs/05 §12).
    func refreshBreakReminder(preferences: Preferences?) async {
        if preferences?.breakReminderMinutes != nil {
            breakReminderIsOnServer = true
            return
        }
        guard capabilities.isNextcloudSocial else {
            breakReminderIsOnServer = false
            return
        }
        do {
            let answer = try await client.decode(
                BreakReminderSetting.self, from: .readerSettings.breakReminder)
            breakReminderIsOnServer = true
            let minutes = max(0, answer.minutes)
            if settings.breakReminderMinutes != minutes {
                await updateSettings { $0.breakReminderMinutes = minutes }
            }
        } catch let error as APIError {
            if case .notFound = error { breakReminderIsOnServer = false }
        } catch {}
    }

    /// The break reminder, here and — where it lives there — on the server.
    /// Changed here first, so the picker and the running reminder answer at
    /// once; put back if the server refuses, which the caller says in a
    /// line. Returns whether the choice stands.
    @discardableResult
    public func setBreakReminderMinutes(_ minutes: Int) async -> Bool {
        let minutes = min(max(0, minutes), BreakReminderMinutes.maximum)
        let previous = settings.breakReminderMinutes
        guard minutes != previous else { return true }
        await updateSettings { $0.breakReminderMinutes = minutes }
        guard capabilities.isNextcloudSocial, breakReminderIsOnServer != false else {
            return true
        }
        do {
            let answer = try await client.decode(
                BreakReminderSetting.self, from: .readerSettings.setBreakReminder(minutes: minutes))
            breakReminderIsOnServer = true
            let stored = max(0, answer.minutes)
            if stored != settings.breakReminderMinutes {
                await updateSettings { $0.breakReminderMinutes = stored }
            }
            return true
        } catch {
            if breakReminderIsOnServer == nil, let apiError = error as? APIError,
                case .notFound = apiError
            {
                // An Aloha Social from before the setting: it stays here.
                breakReminderIsOnServer = false
                return true
            }
            await updateSettings { $0.breakReminderMinutes = previous }
            await handle(error)
            return false
        }
    }

    /// Sends this account's digest times, delivery mode and quiet hours to the
    /// server, which applies them to the Nextcloud notifications it delivers.
    /// What this app does not edit — the passthrough switches — goes back as
    /// the server last said, read first if it never has been.
    public func pushNotificationDelivery() async {
        guard capabilities.isNextcloudSocial else { return }
        if serverNotificationDelivery == nil {
            serverNotificationDelivery = try? await client.decode(
                NotificationDeliverySettings.self, from: .readerSettings.notificationDelivery)
        }
        let outgoing = settings.serverDelivery(
            keeping: serverNotificationDelivery ?? NotificationDeliverySettings())
        do {
            serverNotificationDelivery = try await client.decode(
                NotificationDeliverySettings.self,
                from: .readerSettings.setNotificationDelivery(outgoing))
        } catch {
            await handle(error)
        }
    }

    /// Whether the server bundles favourites, boosts and follows into one
    /// push an hour; `nil` where it has not said, or has no such setting.
    /// Lives only on the server: it is the server that holds the pushes back,
    /// and this app's own polled alerts have the digest for the same wish.
    public var hourlyBatching: Bool? { serverNotificationDelivery?.hourlyBatching }

    /// Reads the server's delivery setting once, for a settings screen opened
    /// before the session's own refresh got to it.
    public func loadNotificationDeliveryIfNeeded() async {
        guard capabilities.isNextcloudSocial, serverNotificationDelivery == nil else { return }
        serverNotificationDelivery = try? await client.decode(
            NotificationDeliverySettings.self, from: .readerSettings.notificationDelivery)
    }

    /// Turns the hourly bundles on or off. The switch moves at once and goes
    /// back if the server refuses, like "Show numbers"; the rest of the
    /// setting goes with it as this app holds it, because the server writes
    /// nothing when one field of a PATCH fails to validate.
    public func setHourlyBatching(_ on: Bool) async {
        guard capabilities.isNextcloudSocial, var server = serverNotificationDelivery,
            server.hourlyBatching != nil
        else { return }
        let previous = server
        server.hourlyBatching = on
        serverNotificationDelivery = server
        let outgoing = settings.serverDelivery(keeping: server)
        do {
            serverNotificationDelivery = try await client.decode(
                NotificationDeliverySettings.self,
                from: .readerSettings.setNotificationDelivery(outgoing))
        } catch {
            serverNotificationDelivery = previous
            await handle(error)
        }
    }
}

/// A value transform on a store type: no isolation of its own, so the
/// settings closures, which run wherever they are called, can use it.
nonisolated extension AccountSettings {
    /// Quiet hours are a start and an end; one without the other is none.
    var hasQuietHours: Bool { quietHoursStart != nil && quietHoursEnd != nil }

    /// On at 22:00 to 7:00 until the person says otherwise, or off.
    mutating func setQuietHours(_ isOn: Bool) {
        guard isOn != hasQuietHours else { return }
        quietHoursStart = isOn ? 22 : nil
        quietHoursEnd = isOn ? 7 : nil
    }

    /// The server's delivery, in this app's terms: whole hours, at most four
    /// digest times, quiet hours as a start and an end or none at all.
    mutating func adopt(_ delivery: NotificationDeliverySettings) {
        notificationDeliveryMode = delivery.mode == .digest ? .digest : .immediate
        let hours = delivery.times.compactMap(NotificationDeliverySettings.hour(of:))
        // An empty list on the server is its own default; the app's is 08:00.
        if !hours.isEmpty {
            digestTimes = Array(hours.prefix(NotificationDeliverySettings.maximumTimes))
        }
        let from = NotificationDeliverySettings.hour(of: delivery.quietFrom)
        let to = NotificationDeliverySettings.hour(of: delivery.quietTo)
        if let from, let to {
            quietHoursStart = from
            quietHoursEnd = to
        } else {
            quietHoursStart = nil
            quietHoursEnd = nil
        }
    }

    /// This account's delivery as the server writes it, on top of what the
    /// server already holds.
    func serverDelivery(
        keeping server: NotificationDeliverySettings
    ) -> NotificationDeliverySettings {
        var outgoing = server
        outgoing.mode = notificationDeliveryMode == .digest ? .digest : .instant
        let times = digestTimes.isEmpty ? [8] : digestTimes
        outgoing.times = Array(
            times.prefix(NotificationDeliverySettings.maximumTimes)
                .map(NotificationDeliverySettings.wireTime(hour:)))
        if let start = quietHoursStart, let end = quietHoursEnd {
            outgoing.quietFrom = NotificationDeliverySettings.wireTime(hour: start)
            outgoing.quietTo = NotificationDeliverySettings.wireTime(hour: end)
        } else {
            outgoing.quietFrom = ""
            outgoing.quietTo = ""
        }
        return outgoing
    }
}
