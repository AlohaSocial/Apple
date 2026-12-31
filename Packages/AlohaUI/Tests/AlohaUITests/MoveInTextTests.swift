// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation
import Testing

@testable import AlohaUI

@Suite("What the app says about a move here")
@MainActor
struct MoveInTextTests {
    private func move(
        _ status: MigrationImport.Status, total: Int = 0, done: Int = 0,
        lines: [(key: String, value: String)] = [], step: String = "", stepCount: Int = 0,
        waiting: MigrationImport.Waiting? = nil
    ) -> MigrationImport {
        MigrationImport(
            id: "1", kind: .moveIn, status: status, total: total, done: done,
            report: MigrationReport(lines: lines), options: .init(acct: "a@old.example"),
            step: step, stepCount: stepCount, waiting: waiting)
    }

    private func readiness(_ changes: [String: Any] = [:]) throws -> MoveInReadiness {
        var answer: [String: Any] = [
            "ready": true, "cron": true, "reachable": true, "alias": true, "arrived": "done",
            "moved": false, "approves_followers": false, "followers": 1,
        ]
        answer.merge(changes) { $1 }
        return try AlohaJSON.decoder.decode(
            MoveInReadiness.self, from: JSONSerialization.data(withJSONObject: answer))
    }

    @Test("A move that waits for the follow limit says how far it is and that it goes on")
    func waiting() {
        let text = MigrationImportText.progress(
            move(
                .queued, total: 1200, done: 850,
                waiting: .init(until: .now, reason: .followLimit)))
        #expect(text.contains("only so many accounts an hour"))
        #expect(text.contains(" · "))
    }

    @Test("Before anything can be counted, it says what is being read")
    func reading() {
        #expect(
            MigrationImportText.progress(move(.running, step: "reading-posts", stepCount: 60))
                .contains("60 so far"))
    }

    @Test("Nothing is missing when all came or an older server does not say")
    func complete() {
        #expect(MigrationImportText.missing(move(.done)).isEmpty)
        #expect(
            MigrationImportText.missing(move(.done, lines: [("following_complete", "yes")])).isEmpty
        )
    }

    @Test("What is missing names the numbers and the way round")
    func missing() {
        let lines = MigrationImportText.missing(
            move(
                .done,
                lines: [
                    ("following_complete", "no"), ("following_incomplete", "unreachable"),
                    ("following_found", "300"), ("following_total", "900"),
                    ("posts_complete", "no"), ("posts_incomplete", "hidden"),
                ]))
        #expect(lines.count == 2)
        #expect(lines[0].contains("300 of the 900"))
        #expect(lines[1].contains("Export the archive"))
    }

    @Test("Every check is met on an account that is ready")
    func ready() throws {
        let checks = MoveInCheck.all(try readiness())
        #expect(checks.count == 4)
        #expect(checks.allSatisfy { $0.isMet })
    }

    @Test("Each thing out of order is its own check")
    func notReady() throws {
        let checks = MoveInCheck.all(
            try readiness([
                "ready": false, "cron": false, "alias": false, "arrived": "running",
                "approves_followers": true,
            ]))
        #expect(
            checks.filter { !$0.isMet }.map(\.id) == [.arrived, .cron, .alias, .approvesFollowers])
    }

    @Test("A duration is rounded up")
    func duration() {
        #expect(MigrationView.duration(1) == MigrationView.duration(5))
        #expect(MigrationView.duration(41) == MigrationView.duration(45))
        #expect(MigrationView.duration(61) == MigrationView.duration(120))
        #expect(MigrationView.duration(61) != MigrationView.duration(60))
    }
}
