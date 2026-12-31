// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation
import Observation

/// The list of servers somebody without an account can choose from.
@Observable
final class DirectoryModel {
    enum Phase: Equatable {
        case loading
        case loaded(AlohaDirectory.Listing)
        case failed(AlohaDirectory.LoadFailure)
    }

    /// A server somebody opened, and what the server itself said about it.
    struct Choice: Hashable, Identifiable {
        var server: DirectoryServer
        /// False for a server the list has as full or closed: it can be read
        /// about, not joined.
        var isOpen: Bool
        /// Where the server creates accounts, when it names a page of its own.
        var signupPage: URL?

        var id: String { server.id }
    }

    /// Why a chosen server was not opened, shown with that server.
    struct Refusal: Equatable {
        enum Reason { case closed, unreachable }
        var server: DirectoryServer
        var reason: Reason
    }

    private(set) var phase: Phase = .loading
    private(set) var refusal: Refusal?
    /// The server being asked whether it still takes new accounts.
    private(set) var asking: DirectoryServer.ID?
    var choice: Choice?
    var onlyBluesky = false

    /// Servers that turned out to take nobody since the list was made.
    private var closed: Set<DirectoryServer.ID> = []
    private let directory: AlohaDirectory
    private let language: String?

    /// `language` is the device's first one, not the one the app is shown in:
    /// the app speaks fewer languages than the servers do.
    init(directory: AlohaDirectory, language: String? = Locale.preferredLanguages.first) {
        self.directory = directory
        self.language = language
    }

    /// What the filter leaves, in the order it is shown.
    var servers: [DirectoryServer] {
        guard case .loaded(let listing) = phase else { return [] }
        return DirectoryServer.ordered(
            listing.servers.filter { !onlyBluesky || $0.supportsBluesky }, language: language)
    }

    /// The first of `servers` that can be joined.
    func suggestion(in servers: [DirectoryServer]) -> DirectoryServer.ID? {
        servers.first { $0.canBeJoined && !closed.contains($0.id) }?.id
    }

    func load() async {
        // A list already on the screen stays there while the next is fetched.
        if case .failed = phase { phase = .loading }
        do {
            phase = .loaded(try await directory.servers())
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(error)
        }
    }

    /// Opens `server`, once it has said that it still takes new accounts. A
    /// second choice made meanwhile replaces the first.
    func choose(_ server: DirectoryServer) async {
        refusal = nil
        guard server.canBeJoined else {
            asking = nil
            choice = Choice(server: server, isOpen: false)
            return
        }
        asking = server.id
        let signup = await directory.signup(at: server)
        guard asking == server.id else { return }
        asking = nil
        switch signup {
        case .open(let page):
            closed.remove(server.id)
            choice = Choice(server: server, isOpen: true, signupPage: page)
        case .closed:
            closed.insert(server.id)
            refusal = Refusal(server: server, reason: .closed)
        case .unreachable:
            refusal = Refusal(server: server, reason: .unreachable)
        }
    }

    /// Leaves an answer still on its way unheard, so that it does not open a
    /// screen over the one the person went on to.
    func stopAsking() { asking = nil }
}
