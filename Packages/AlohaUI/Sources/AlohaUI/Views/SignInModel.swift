// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import AuthenticationServices
import Foundation
import OSLog
import Observation

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor
@Observable
public final class SignInModel {
    public enum Phase {
        case idle
        case probing
        case found(ServerProbe.Outcome)
        case authorising
        case failed(Failure)
    }

    public struct Failure {
        public var message: String
        public var attempted: [ServerProbe.Candidate]
        /// Only offered where the shape of the failure suggests a Nextcloud
        /// that has not had the rewrite rules applied.
        public var offersServerSnippet: Bool
        /// Where to finish setting the account up, when that is what is
        /// wrong: Aloha Social signs a Nextcloud user in, then asks them to
        /// choose a username in a browser first (`account-not-set-up`).
        public var setupURL: URL? = nil
    }

    public private(set) var phase: Phase = .idle
    public private(set) var currentCandidate: String?
    /// Whether the web step is a sign-up that then goes on to sign in.
    public private(set) var isCreatingAccount = false
    public var manualBase = ""

    private var outcome: ServerProbe.Outcome?
    private var typedHost = ""
    private let logger = Logger(subsystem: "social.aloha.app", category: "signin")

    public init() {}

    /// Back to the address field, with any failure cleared — the person is
    /// typing a different address.
    public func reset() {
        outcome = nil
        typedHost = ""
        currentCandidate = nil
        manualBase = ""
        phase = .idle
    }

    // MARK: - Connecting

    /// The sign-in screen's one action: find the server, then go straight on
    /// to its own approval page. There is no "found your server" stop in
    /// between — the address was the person's whole answer, and the web
    /// login is where they see whose server it is.
    public func connect(
        _ typed: String, environment: AppEnvironment, onSuccess: @escaping () -> Void
    ) async {
        isCreatingAccount = false
        await probe(typed, environment: environment)
        guard case .found = phase else { return }
        await authorise(environment: environment, onSuccess: onSuccess)
    }

    /// Somebody new on `server`: its own sign-up page first, which goes on
    /// to the approval that signs this app in.
    public func createAccount(
        at server: DirectoryServer, environment: AppEnvironment, onSuccess: @escaping () -> Void
    ) async {
        isCreatingAccount = true
        await probe(server.domain, environment: environment)
        guard case .found(let outcome) = phase else { return }
        guard let page = outcome.signUpPage else {
            phase = .failed(
                Failure(
                    message: String(
                        localized: "\(server.name) is not taking new people right now.",
                        bundle: .module,
                        comment: "Sign-up failure; the argument is the server's name"),
                    attempted: [], offersServerSnippet: false))
            return
        }
        await authorise(environment: environment, signUpPage: page, onSuccess: onSuccess)
    }

    /// Whether a sign-in stopped because the person closed the approval page
    /// (or the sheet that asked for it) rather than because something broke.
    /// That is a change of mind, not a failure: it goes back to the field
    /// with nothing to apologise for.
    static func isUserCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? ASWebAuthenticationSessionError {
            return error.code == .canceledLogin
        }
        if let error = error as? WebAuthenticator.AuthenticationError {
            return error == .cancelled
        }
        return false
    }

    // MARK: - Probing

    public func probe(_ typed: String, environment: AppEnvironment) async {
        guard let address = ServerProbe.ServerAddress(typed: typed) else {
            phase = .failed(
                Failure(
                    message: String(
                        localized: "That doesn't look like a server address.",
                        bundle: .module, comment: "Sign-in validation failure"),
                    attempted: [], offersServerSnippet: false))
            return
        }

        typedHost = address.host
        phase = .probing
        currentCandidate = ServerProbe.candidates(for: address).first?.base.absoluteString

        let probe = ServerProbe(transport: environment.transport)
        do {
            let found = try await probe.discover(address)
            outcome = found
            phase = .found(found)
        } catch let failure as ServerProbe.ProbeFailure {
            switch failure {
            case .noCandidateAnswered(let attempted):
                // What was tried is for whoever runs the server, not for the
                // screen: the log keeps it, the screen keeps one line.
                logger.notice(
                    "no API found; tried \(attempted.map(\.base.absoluteString), privacy: .public)")
                phase = .failed(
                    Failure(
                        message: String(
                            localized: "No Nextcloud or Mastodon server answered at that address.",
                            bundle: .module, comment: "Sign-in discovery failure"),
                        attempted: attempted,
                        offersServerSnippet: true))
            case .malformedAddress:
                phase = .failed(
                    Failure(
                        message: String(
                            localized: "That address couldn't be understood.",
                            bundle: .module, comment: "Sign-in discovery failure"),
                        attempted: [], offersServerSnippet: false))
            }
        } catch {
            phase = .failed(
                Failure(
                    message: error.localizedDescription, attempted: [], offersServerSnippet: false))
        }
        currentCandidate = nil
    }

    /// Finds the server of an account that is already on this device, for
    /// signing it in again.
    ///
    /// The account remembers the API base it signed in at, which is a better
    /// answer than discovery: discovery could settle on another candidate,
    /// and a manual base from "Advanced" would not be found again at all. If
    /// that base no longer answers — the server moved — discovery from the
    /// host is the fallback, exactly as if the address had been typed.
    public func resolveKnownServer(
        apiBase: URL, host: String, environment: AppEnvironment
    ) async {
        isCreatingAccount = false
        typedHost = host
        phase = .probing
        currentCandidate = apiBase.absoluteString
        let probe = ServerProbe(transport: environment.transport)
        guard let resolved = await probe.resolveInstance(base: apiBase) else {
            await self.probe(host, environment: environment)
            return
        }
        let nodeInfo = await probe.fetchNodeInfo(origin: resolved.base.originString)
        let known = ServerProbe.Outcome(
            apiBase: resolved.base, instance: resolved.instance, nodeInfo: nodeInfo,
            winningCandidate: ServerProbe.Candidate(
                rank: 1, base: resolved.base,
                explanation: String(
                    localized: "the address this account signed in at",
                    bundle: .module, comment: "Known candidate explanation")),
            attempted: [])
        currentCandidate = nil
        outcome = known
        phase = .found(known)
    }

    /// The documented-unsupported escape hatch for an unusual deployment.
    public func useManualBase(environment: AppEnvironment) async {
        guard var typed = URL(string: manualBase.trimmingCharacters(in: .whitespaces)) else {
            return
        }
        if !typed.absoluteString.hasSuffix("/") {
            typed = URL(string: typed.absoluteString + "/") ?? typed
        }

        isCreatingAccount = false
        phase = .probing
        let probe = ServerProbe(transport: environment.transport)
        // The base the instance answered under, not the one typed: a typed
        // address that redirects would otherwise sign in at the wrong host.
        guard let resolved = await probe.resolveInstance(base: typed) else {
            phase = .failed(
                Failure(
                    message: String(
                        localized: "Nothing answered at that address.",
                        bundle: .module, comment: "Manual API base failure"),
                    attempted: [], offersServerSnippet: false))
            return
        }

        let (url, instance) = (resolved.base, resolved.instance)
        let nodeInfo = await probe.fetchNodeInfo(origin: url.originString)
        let manual = ServerProbe.Outcome(
            apiBase: url, instance: instance, nodeInfo: nodeInfo,
            winningCandidate: ServerProbe.Candidate(
                rank: 6, base: url,
                explanation: String(
                    localized: "the address you entered", bundle: .module,
                    comment: "Manual candidate explanation")),
            attempted: [])
        outcome = manual
        phase = .found(manual)
    }

    // MARK: - Authorising

    /// With `signUpPage`, the browser starts there instead of at the
    /// approval page.
    public func authorise(
        environment: AppEnvironment, signUpPage: URL? = nil, onSuccess: @escaping () -> Void
    ) async {
        guard let outcome else { return }
        phase = .authorising

        let service = OAuthService(transport: environment.transport)
        // The domain the server reports is only what handles are written
        // with. Which registration is used and which account a sign-in renews
        // go by the API address actually reached, `outcome.apiBase`: a server
        // can claim any domain, another server's included.
        let host = outcome.instance.domain.isEmpty ? typedHost : outcome.instance.domain

        do {
            // The registration is cached per server and reused for every
            // account there — safe because Nextcloud Social moved
            // authorisations to a table of their own, so one app row holds
            // many tokens.
            let registration: ClientRegistration
            if let cached = environment.clientRegistration(for: outcome.apiBase) {
                registration = cached
            } else {
                let application = try await service.registerApplication(base: outcome.apiBase)
                guard let clientID = application.clientID,
                    let clientSecret = application.clientSecret
                else { throw APIError.invalidResponse }

                registration = try environment.saveClientRegistration(
                    clientID: clientID, clientSecret: clientSecret, for: outcome.apiBase)
            }

            let endpoints = await service.discoverEndpoints(base: outcome.apiBase)
            guard
                let request = service.makeAuthorisationRequest(
                    endpoints: endpoints, clientID: registration.clientID)
            else { throw APIError.invalidResponse }

            let page = signUpPage.flatMap { service.signUpPage($0, continuing: request) }
            let callback = try await presentWebAuthentication(
                url: page ?? request.url, state: request.state)
            let code = try service.extractCode(from: callback, expectedState: request.state)

            let token = try await service.exchange(
                code: code, endpoints: endpoints, clientID: registration.clientID,
                clientSecret: registration.clientSecret,
                verifier: endpoints.supportsPKCE ? request.pkce.verifier : nil)

            let client = APIClient(
                accountID: UUID(), apiBase: outcome.apiBase,
                accessToken: token.accessToken, transport: environment.transport)
            let account = try await client.decode(
                Account.self, from: Endpoint.session.verifyCredentials)

            let detector = CapabilityDetector(transport: environment.transport)
            let capabilities = await detector.detect(
                apiBase: outcome.apiBase, accessToken: token.accessToken,
                instance: outcome.instance, nodeInfo: outcome.nodeInfo)

            _ = try await environment.addAccount(
                instanceHost: host, apiBase: outcome.apiBase, account: account,
                capabilities: capabilities, token: token.accessToken)

            onSuccess()
        } catch let error where Self.isUserCancellation(error) {
            // Closed the approval page: back to the field, quietly.
            logger.info("sign-in cancelled by the person")
            phase = .idle
        } catch {
            logger.error("sign-in failed: \(String(describing: error), privacy: .public)")
            let apiError = error as? APIError
            let missingActor = apiError?.isMissingSocialActor == true
            phase = .failed(
                Failure(
                    message: missingActor
                        ? String(
                            localized:
                                "Your account isn't set up yet. Open Aloha Social in a web browser and choose your username.",
                            bundle: .module, comment: "HTTP 403, account not set up")
                        : (apiError?.errorDescription
                            ?? String(
                                localized: "Signing in didn't finish.",
                                bundle: .module, comment: "Sign-in authorisation failure")),
                    attempted: [], offersServerSnippet: false,
                    setupURL: missingActor
                        ? socialSetupURL(for: outcome)
                        : (apiError?.isAccountNotSetUp == true
                            ? (apiError?.accountSetupURL ?? socialSetupURL(for: outcome))
                            : nil)))
        }
    }

    /// The Social app's own address on this server, where a Nextcloud user
    /// chooses the username their actor gets.
    private func socialSetupURL(for outcome: ServerProbe.Outcome) -> URL? {
        if outcome.apiBase.path.contains("apps/social") { return outcome.apiBase }
        return URL(string: outcome.apiBase.originString)?
            .appending(path: "index.php/apps/social/")
    }

    private func presentWebAuthentication(url: URL, state: String) async throws -> URL {
        try await WebAuthenticator.shared.authenticate(url: url, state: state)
    }

    public func copyServerSnippet() {
        #if canImport(UIKit)
            UIPasteboard.general.string = ServerProbe.webServerSnippet
        #elseif canImport(AppKit)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(ServerProbe.webServerSnippet, forType: .string)
        #endif
    }
}
