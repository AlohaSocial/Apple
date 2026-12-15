// SPDX-License-Identifier: MIT

import Foundation

/// `{"minutes": N}`: the shape of `GET` and `PATCH /api/v1/social/break_reminder`,
/// the reader's own break reminder on Aloha Social. `0` is no reminder.
public struct BreakReminderSetting: Codable, Sendable, Hashable {
    public var minutes: Int

    public init(minutes: Int) { self.minutes = minutes }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        minutes = try container.decode(LenientInt.self, forKey: .minutes).wrappedValue
    }

    enum CodingKeys: String, CodingKey { case minutes }
}

/// The break reminder's choices, and what a stored value means.
///
/// The same on every Aloha client: Off, 15, 30, 45 minutes, 1, 1.5 and 2
/// hours. A value set elsewhere that is none of these is shown as one more
/// choice rather than snapped to the nearest.
public enum BreakReminderMinutes {
    /// Where nothing was ever chosen, on the server or here.
    public static let defaultValue = 30

    /// The choices offered, in minutes, in order. `0` is Off.
    public static let choices = [0, 15, 30, 45, 60, 90, 120]

    /// The largest value the server accepts.
    public static let maximum = 1440

    /// The choices to show for a stored `current`: the usual ones, with
    /// `current` among them in order when it is not one of them already.
    public static func choices(including current: Int) -> [Int] {
        let current = max(0, current)
        guard !choices.contains(current) else { return choices }
        return (choices + [current]).sorted()
    }

    /// The limit the clock uses for a stored value: `nil` for no reminder.
    /// Nothing stored is the default; `0` or less is off.
    public static func limit(_ minutes: Int?) -> Int? {
        let minutes = minutes ?? defaultValue
        return minutes > 0 ? minutes : nil
    }
}
