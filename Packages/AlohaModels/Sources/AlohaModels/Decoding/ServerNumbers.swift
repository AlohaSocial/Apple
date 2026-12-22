// SPDX-License-Identifier: MIT

import Foundation

/// Numbers from a server, brought into a range Swift can hold.
///
/// `Int(_: Double)` and `Duration.seconds(_: Double)` trap on a value they
/// cannot represent, and any JSON number may be one: 9223372036854775807 read
/// as a `Double` is already one past `Int.max`. A server must not be able to
/// end the app that way, so everything it sends is converted here.
extension Int {
    /// `value` without its fraction, the nearest `Int` where it is out of
    /// range, and zero where it is no number at all.
    public init(fromServer value: Double) {
        self =
            value.isNaN ? 0 : Int(exactly: value.rounded(.towardZero)) ?? (value < 0 ? .min : .max)
    }

    /// The most a server's count is taken for. Far beyond any real one, and
    /// far enough from `Int.max` that liking a post or adding up a week's
    /// numbers cannot overflow either.
    static let largestServerCount = Int(exactly: 1_000_000_000_000 as Int64) ?? Int.max / 64

    var boundedServerCount: Int {
        Swift.min(Swift.max(self, -Self.largestServerCount), Self.largestServerCount)
    }
}

extension Duration {
    /// Seconds a server named, never negative and at most some thirty years.
    public static func fromServer(seconds: Double) -> Duration {
        .seconds(seconds.isNaN ? 0 : min(max(0, seconds), 999_999_999))
    }
}

/// An id a server sent as a JSON number, digit for digit.
enum NumericID {
    static func string(in container: any SingleValueDecodingContainer) -> String? {
        if let int = try? container.decode(Int64.self) { return String(int) }
        if let int = try? container.decode(UInt64.self) { return String(int) }
        guard let double = try? container.decode(Double.self), double.isFinite else { return nil }
        if let int = Int64(exactly: double.rounded(.towardZero)) { return String(int) }
        // Beyond 64 bits. Clamping would give different things the same id.
        return (try? container.decode(Decimal.self)).map { "\($0)" } ?? String(double)
    }
}
