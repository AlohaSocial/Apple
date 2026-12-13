// SPDX-License-Identifier: MIT

import AlohaNetwork
import AlohaStore
import AuthenticationServices
import Foundation
import Testing

@testable import AlohaUI

/// The one-screen sign-in: Continue finds the server and goes on, a failure
/// is one line under the field, and closing the web login is not a failure.
@Suite("One-screen sign-in")
@MainActor
struct SimpleSignInTests {
    private func environment(_ server: MockAPIServer) -> AppEnvironment {
        AppEnvironment(
            container: StoreContainer.make(inMemory: true), transport: server,
            credentials: CredentialStore(inMemory: true))
    }

    @Test("Closing the approval page counts as changing your mind, not failing")
    func cancellationIsQuiet() {
        #expect(
            SignInModel.isUserCancellation(
                ASWebAuthenticationSessionError(.canceledLogin)))
        #expect(SignInModel.isUserCancellation(WebAuthenticator.AuthenticationError.cancelled))
        #expect(SignInModel.isUserCancellation(CancellationError()))
        // A real failure still says so.
        #expect(
            !SignInModel.isUserCancellation(
                ASWebAuthenticationSessionError(.presentationContextInvalid)))
        #expect(
            !SignInModel.isUserCancellation(WebAuthenticator.AuthenticationError.couldNotPresent))
        #expect(!SignInModel.isUserCancellation(APIError.invalidResponse))
    }

    @Test("Something that is not an address fails on the spot, without the setup escape hatch")
    func notAnAddress() async {
        let model = SignInModel()
        var signedIn = false
        await model.connect(
            "not a server", environment: environment(MockAPIServer(configuration: .mastodon43))
        ) { signedIn = true }

        guard case .failed(let failure) = model.phase else {
            Issue.record("Expected an inline failure: \(model.phase)")
            return
        }
        #expect(!failure.offersServerSnippet)
        #expect(!signedIn)
    }

    @Test(
        "An address where nothing answers offers the server snippet and stops before the web step")
    func nothingAnswers() async {
        let model = SignInModel()
        var signedIn = false
        await model.connect(
            "nothing.example.test",
            environment: environment(MockAPIServer(configuration: .nextcloudSocialWithRewrite))
        ) { signedIn = true }

        guard case .failed(let failure) = model.phase else {
            Issue.record("Expected an inline failure: \(model.phase)")
            return
        }
        #expect(failure.offersServerSnippet)
        #expect(!signedIn)
    }

    @Test("Editing after a failure clears it")
    func resetClearsFailure() async {
        let model = SignInModel()
        await model.connect(
            "not a server", environment: environment(MockAPIServer(configuration: .mastodon43))
        ) {}
        model.reset()
        guard case .idle = model.phase else {
            Issue.record("Reset left \(model.phase)")
            return
        }
    }
}
