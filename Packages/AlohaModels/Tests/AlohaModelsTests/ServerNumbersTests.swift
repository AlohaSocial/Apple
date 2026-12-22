// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaModels

/// Numbers no conversion may trap on, whatever a server sends.
@Suite("Numbers from a server")
struct ServerNumbersTests {
    private struct Box: Decodable {
        @FlexibleID var id: String
        @FlexibleOptionalID var other: String?
        @LenientInt var count: Int
    }

    private func box(id: String = "1", other: String = "null", count: String = "0") throws -> Box {
        try AlohaJSON.decoder.decode(
            Box.self, from: Data(#"{"id": \#(id), "other": \#(other), "count": \#(count)}"#.utf8))
    }

    @Test("A value out of range becomes the nearest Int")
    func clamps() {
        #expect(Int(fromServer: 9_223_372_036_854_775_808) == .max)
        #expect(Int(fromServer: -1e300) == .min)
        #expect(Int(fromServer: .infinity) == .max)
        #expect(Int(fromServer: .nan) == 0)
        #expect(Int(fromServer: 12.9) == 12)
        #expect(Int(fromServer: -12.9) == -12)
    }

    @Test("A duration is bounded and never negative")
    func durations() {
        #expect(Duration.fromServer(seconds: 1e300) == .seconds(999_999_999))
        #expect(Duration.fromServer(seconds: .nan) == .zero)
        #expect(Duration.fromServer(seconds: -3) == .zero)
        #expect(Duration.fromServer(seconds: 12.5) == .milliseconds(12_500))
    }

    @Test(
        "A count of any size decodes, with room left to count one up",
        arguments: [
            "9223372036854775807", "1e30", "18446744073709551615", #""9223372036854775807""#,
        ])
    func counts(raw: String) throws {
        let count = try box(count: raw).count
        #expect(count == Int.largestServerCount)
        #expect(!count.addingReportingOverflow(count).overflow)
    }

    @Test("An ordinary count is untouched")
    func ordinaryCounts() throws {
        #expect(try box(count: "1234567890").count == 1_234_567_890)
        #expect(try box(count: "3.0").count == 3)
        #expect(try box(count: #""42""#).count == 42)
    }

    @Test("Numeric ids beyond Int64 stay distinct")
    func ids() throws {
        #expect(try box(id: "9223372036854775807").id == "9223372036854775807")
        #expect(try box(id: "9223372036854775808").id == "9223372036854775808")
        #expect(try box(other: "18446744073709551615").other == "18446744073709551615")
        #expect(
            try box(id: "36893488147419103232").id != box(id: "36893488147419103233000").id)
        #expect(try box(id: "17.0").id == "17")
    }

    @Test("Media dimensions no picture has do not end the app")
    func mediaDimensions() throws {
        let json = """
            {"id": "1", "type": "video", "url": "https://example.com/v.mp4", "meta":
             {"original": {"width": 9223372036854775807, "height": "1e40", "bitrate": -1e25,
                           "frame_rate": 9223372036854775807}}}
            """
        let media = try AlohaJSON.decoder.decode(MediaAttachment.self, from: Data(json.utf8))
        #expect(media.meta?.original?.width == .max)
        #expect(media.meta?.original?.height == .max)
        #expect(media.meta?.original?.bitrate == .min)
        #expect(media.meta?.original?.frameRate == String(Int.max))
    }

    @Test("Tag history from a server adds up without overflowing")
    func tagHistory() {
        let day = Tag.History(day: "1", uses: "9223372036854775807", accounts: "2")
        #expect(day.usesCount == Int.largestServerCount)
        #expect(day.accountsCount == 2)
    }
}
