// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation
import Testing

@testable import AlohaUI

private func defaults() -> UserDefaults {
    let name = "getting-started-tests-\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: name)!
    suite.removePersistentDomain(forName: name)
    return suite
}

@Suite("Getting started: when it is offered")
struct GettingStartedTests {
    @Test("Offered to an account that follows almost nobody, once")
    func offer() {
        #expect(GettingStarted.shouldOffer(followingCount: 0, isSettled: false))
        #expect(GettingStarted.shouldOffer(followingCount: 2, isSettled: false))
        #expect(!GettingStarted.shouldOffer(followingCount: 3, isSettled: false))
        #expect(!GettingStarted.shouldOffer(followingCount: 0, isSettled: true))
    }

    @Test("Remembered per account")
    func perAccount() {
        let store = defaults()
        let first = UUID()
        let second = UUID()
        #expect(!GettingStarted.isSettled(accountID: first, defaults: store))
        GettingStarted.markSettled(accountID: first, defaults: store)
        #expect(GettingStarted.isSettled(accountID: first, defaults: store))
        #expect(!GettingStarted.isSettled(accountID: second, defaults: store))
    }

    /// A plain Mastodon has trends and suggestions but none of the move-in
    /// tools; a server with nothing gets no steps and the fallback.
    @Test("Steps the server cannot take are left out")
    func steps() {
        #expect(
            GettingStarted.steps(hasTags: true, hasPeople: true, canBringFollows: true)
                == [.interests, .people, .bringFollows])
        #expect(
            GettingStarted.steps(hasTags: true, hasPeople: true, canBringFollows: false)
                == [.interests, .people])
        #expect(
            GettingStarted.steps(hasTags: false, hasPeople: true, canBringFollows: false)
                == [.people])
        #expect(
            GettingStarted.steps(hasTags: false, hasPeople: false, canBringFollows: false)
                .isEmpty)
    }
}

@Suite("Getting started: a failed load is not an empty server")
struct GettingStartedLoadTests {
    @Test("Offline says so, rather than that there are no suggestions")
    func offline() {
        let offline = APIError.transport(URLError(.notConnectedToInternet))
        #expect(
            GettingStarted.loadFailure(hasContent: false, errors: [offline, offline]) != nil)
        #expect(
            GettingStarted.loadFailure(
                hasContent: false,
                errors: [APIError.notFound(), APIError.server(status: 503, body: nil)]) != nil)
    }

    @Test("A server without the routes, or with nothing in them, has no suggestions")
    func unsupported() {
        #expect(GettingStarted.loadFailure(hasContent: false, errors: []) == nil)
        #expect(
            GettingStarted.loadFailure(
                hasContent: false, errors: [APIError.notFound(), APIError.forbidden(message: nil)])
                == nil)
    }

    @Test("One answer is enough to go on with")
    func partial() {
        let offline = APIError.transport(URLError(.timedOut))
        #expect(GettingStarted.loadFailure(hasContent: true, errors: [offline]) == nil)
    }
}
