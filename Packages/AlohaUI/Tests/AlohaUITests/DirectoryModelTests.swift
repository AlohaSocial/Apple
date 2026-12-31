// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation
import Testing

@testable import AlohaUI

@Suite("The list of servers to join")
@MainActor
struct DirectoryModelTests {
    private func model(
        _ scenario: MockDirectory.Scenario = .listed, language: String? = "en-GB"
    ) -> DirectoryModel {
        DirectoryModel(directory: MockDirectory(scenario).makeDirectory(), language: language)
    }

    @Test("Everybody is listed until the filter is on, full servers last")
    func filter() async {
        let model = model(language: "de-DE")
        #expect(model.phase == .loading)
        await model.load()
        #expect(!model.onlyBluesky)
        #expect(
            model.servers.map(\.name) == ["Hallo Hamburg", "Atelier", "The Reef", "Full House"])
        model.onlyBluesky = true
        #expect(model.servers.map(\.name) == ["Hallo Hamburg", "Atelier"])
    }

    @Test("The first server that can be joined is suggested")
    func suggestion() async throws {
        let model = model(language: "fr")
        await model.load()
        #expect(model.suggestion(in: model.servers) == "atelier.example.com")
        #expect(model.suggestion(in: Array(model.servers.suffix(1))) == nil)
    }

    @Test("An open server is offered with its own sign-up page")
    func chooseOpen() async throws {
        let model = model()
        await model.load()
        await model.choose(try #require(model.servers.first { $0.name == "Atelier" }))
        #expect(model.choice?.isOpen == true)
        #expect(
            model.choice?.signupPage?.absoluteString
                == "https://atelier.example.com/apps/social/signup")
        #expect(model.refusal == nil && model.asking == nil)
    }

    @Test("A server that has filled up since says so, and is suggested no longer")
    func chooseFilledUp() async throws {
        let model = model()
        await model.load()
        let reef = try #require(model.servers.first { $0.name == "The Reef" })
        #expect(model.suggestion(in: [reef]) == reef.id)
        await model.choose(reef)
        #expect(model.choice == nil)
        #expect(model.refusal == .init(server: reef, reason: .closed))
        #expect(model.suggestion(in: [reef]) == nil)
    }

    @Test("A full server can be read about but not joined, and is not asked")
    func chooseFull() async throws {
        let model = model()
        await model.load()
        await model.choose(try #require(model.servers.last))
        #expect(model.choice?.server.name == "Full House")
        #expect(model.choice?.isOpen == false && model.choice?.signupPage == nil)
    }

    @Test("An empty list is a loaded one, and no answer is a failure")
    func otherStates() async {
        let empty = model(.empty)
        await empty.load()
        guard case .loaded(let listing) = empty.phase else {
            Issue.record("An empty list is not a failure: \(empty.phase)")
            return
        }
        #expect(listing.servers.isEmpty)

        let failing = model(.unreachable)
        await failing.load()
        #expect(failing.phase == .failed(.unreachable))
    }

    @Test("Bluesky, joining and places are said in words")
    func words() {
        func server(
            _ mode: DirectoryServer.SignupMode?, _ capacity: DirectoryServer.Capacity?,
            isOpen: Bool = true, bluesky: Bool = false
        ) -> DirectoryServer {
            DirectoryServer(
                domain: "one.example", name: "One", signupMode: mode, isSignupOpen: isOpen,
                capacity: capacity, supportsBluesky: bluesky)
        }
        #expect(server(.open, .plenty, bluesky: true).blueskyText == "Works with Bluesky")
        #expect(server(.open, .plenty).blueskyText == "No Bluesky")
        #expect(server(.open, .plenty).joiningText == "Open sign-up · Plenty of places")
        #expect(
            server(.approval, .available).joiningText
                == "Sign-up with approval · Places available")
        #expect(server(.open, .few).joiningText == "Open sign-up · A few places left")
        #expect(server(.open, .full, isOpen: false).joiningText == "Open sign-up · Full")
        #expect(server(.open, .available, isOpen: false).joiningText == "Closed to new accounts")
        #expect(server(nil, nil).joiningText.isEmpty)
    }

    @Test("Languages and countries are named in the reader's language")
    func names() {
        let server = DirectoryServer(
            domain: "one.example", name: "One", languages: ["de", "en"], country: "NL")
        let german = Locale(identifier: "de_DE")
        #expect(server.languagesText(in: german)?.contains("Deutsch") == true)
        #expect(server.languagesText(in: german)?.contains("Englisch") == true)
        #expect(server.countryText(in: german) == "Niederlande")
        #expect(DirectoryServer(domain: "one.example", name: "One").languagesText() == nil)
    }
}
