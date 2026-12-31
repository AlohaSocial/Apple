// SPDX-License-Identifier: MIT

import AlohaIntelligence
import AlohaModels
import AlohaNetwork
import AlohaStore
import Foundation

/// A launch mode that boots straight into a populated timeline against
/// `MockAPIServer`, skipping OAuth and the terms gate.
///
/// Exists because no amount of reading finds the bugs that only appear when
/// the app is actually driven — and OAuth cannot be automated. DEBUG only.
#if DEBUG
    public enum MockMode {
        public static let launchArgument = "-AlohaMockServer"
        public static let host = "cloud.example.test"
        private static let mockAccountIDsKey = "aloha.mock.accountIDs"

        /// Serves video over a real loopback socket, because AVFoundation will
        /// not ask the in-process mock for anything. Signing in then happens
        /// against `http://localhost:<port>`, which is the same origin as the
        /// media — so the player sends the account's bearer token, exactly as
        /// it would to a real instance that protects its files.
        public static let mediaLaunchArgument = "-AlohaMockMedia"

        private static var mediaServer: MockMediaServer?

        public static var isMediaMode: Bool {
            CommandLine.arguments.contains(mediaLaunchArgument)
        }

        /// Starts the media socket once, before the first transport is built.
        public static func startMediaServerIfNeeded() {
            guard isMediaMode, mediaServer == nil else { return }
            var behaviour: MockMediaServer.Behaviour = []
            if CommandLine.arguments.contains("-AlohaMockMediaRefuseFile") {
                behaviour.insert(.refuseFile)
            }
            if CommandLine.arguments.contains("-AlohaMockMediaRefuseLadder") {
                behaviour.insert(.refuseLadder)
            }
            if CommandLine.arguments.contains("-AlohaMockMediaStallFile") {
                behaviour.insert(.stallFile)
            }
            mediaServer = MockMediaServer(
                token: "mock-access-token",
                additionalTokens: [MockAPIServer.secondAccountToken], behaviour: behaviour)
        }

        /// The host the mock's fixtures point at: the socket when there is one,
        /// the made-up domain otherwise.
        public static var activeHost: String {
            mediaServer.map { "localhost:\($0.port)" } ?? host
        }

        public static var activeScheme: String {
            mediaServer == nil ? "https" : "http"
        }

        public static var origin: String { "\(activeScheme)://\(activeHost)" }

        public static var isEnabled: Bool {
            CommandLine.arguments.contains(launchArgument)
        }

        /// Mock server, but no account — the sign-in screen, which is
        /// otherwise only reachable before a real OAuth sign-in.
        public static var startsSignedOut: Bool {
            CommandLine.arguments.contains("-AlohaMockNoAccount")
        }

        /// Everything the server refuses, so the offline and error strips can
        /// be seen rather than assumed.
        public static var isFailing: Bool {
            CommandLine.arguments.contains("-AlohaMockFailing")
        }

        /// The seeded account follows nobody, so the getting started flow
        /// offers itself once, as it would to a new account (docs/05 §11).
        /// Without it the seeded accounts are past it, and no tour meets it.
        public static var isFirstRun: Bool {
            CommandLine.arguments.contains("-AlohaMockFirstRun")
        }

        /// The reader has been away: the home and notifications markers sit
        /// well below the newest, and the on-device model is the mock one,
        /// so "Catch me up" is offered on Home and Activities (docs/10 §5).
        public static var isAway: Bool {
            CommandLine.arguments.contains("-AlohaMockCatchUp")
        }

        /// The fixed on-device model (`MockIntelligence`), so the
        /// Intelligence features can be seen on a simulator without Apple
        /// Intelligence. Implied by `-AlohaMockCatchUp`.
        public static var usesMockIntelligence: Bool {
            isAway || CommandLine.arguments.contains("-AlohaMockIntelligence")
        }

        public static func makeTransport() -> any HTTPTransport {
            startMediaServerIfNeeded()
            var scenario: MockAPIServer.Scenario = []
            if isFirstRun { scenario.insert(.newAccount) }
            if isAway { scenario.insert(.awayForAWhile) }
            return MockAPIServer(
                configuration: isFailing ? .timelinesUnavailable : .nextcloudSocialWithRewrite,
                host: activeHost, scheme: activeScheme, statusCount: 40, scenario: scenario)
        }

        /// An Aloha Directory that signs its own lists: four servers, or with
        /// `-AlohaMockDirectoryEmpty` none, or with
        /// `-AlohaMockDirectoryFailing` no answer at all.
        public static func makeDirectory() -> AlohaDirectory {
            let scenario: MockDirectory.Scenario =
                if CommandLine.arguments.contains("-AlohaMockDirectoryEmpty") {
                    .empty
                } else if CommandLine.arguments.contains("-AlohaMockDirectoryFailing") {
                    .unreachable
                } else {
                    .listed
                }
            return MockDirectory(scenario).makeDirectory()
        }

        /// The device's own model, unless a tour asked for the mock one.
        public static func makeIntelligence() -> any IntelligenceProviding {
            usesMockIntelligence ? MockIntelligence() : OnDeviceIntelligence()
        }

        /// Seeds one signed-in account so the shell lands on Home.
        @MainActor
        public static func seedIfNeeded(_ environment: AppEnvironment) async {
            let mediaMode = isMediaMode
            // A route left by an earlier notification or shortcut must not
            // steer a mock UI tour away from its deterministic Home start.
            _ = IntentNavigation.take()
            // The theme is persisted in `UserDefaults`, which survives a
            // relaunch of the same install. A tour that chose a theme left it
            // chosen for whatever ran next, so the screenshots of every other
            // screen depended on test order — and the one test that asserts the
            // system theme follows the system only passed when nothing had
            // chosen one first. The mock always starts from the same place.
            environment.theme = .system
            if CommandLine.arguments.contains("-AlohaMockResetPhotoLayout") {
                UserDefaults.standard.removeObject(forKey: "aloha.photosLayout")
            }
            if CommandLine.arguments.contains("-AlohaMockResetContextColumn") {
                UserDefaults.standard.removeObject(forKey: MacOptions.contextColumnKey)
            }
            // First-run hints, so a tour can dismiss one and prove that it
            // stays dismissed across a relaunch without deleting the app.
            if CommandLine.arguments.contains("-AlohaMockResetHints") {
                for key in UserDefaults.standard.dictionaryRepresentation().keys
                where key.hasPrefix("aloha.hint.") {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
            guard !startsSignedOut else { return }
            TermsGate.recordAcceptance()
            let apiBase = URL(string: "\(origin)/")!
            var mockSessions = environment.sessions.filter(isMockAccount)
            if mediaMode {
                for session in mockSessions {
                    guard await environment.removeAccount(session.id) else { return }
                    forgetMockAccount(session.id)
                }
                mockSessions = environment.sessions.filter(isMockAccount)
            }
            for session in mockSessions {
                await session.updateSettings {
                    $0.enabledModes = FeedMode.defaultEnabled
                    $0.showPopularityCounts = MockAPIServer.showsCountsByDefault
                    if mediaMode {
                        $0.autoplayVideo = true
                        $0.loopShorts = true
                        $0.startMuted = true
                    }
                }
                settleGettingStarted(for: session)
            }
            if !mockSessions.isEmpty {
                if mediaMode, let first = mockSessions.first {
                    environment.setActiveAccount(first.id)
                }
                return
            }

            let probe = ServerProbe(transport: environment.transport)
            guard let outcome = try? await probe.discover(.init(host: activeHost)) else { return }

            let detector = CapabilityDetector(transport: environment.transport)
            let capabilities = await detector.detect(
                apiBase: apiBase, accessToken: "mock-access-token",
                instance: outcome.instance, nodeInfo: outcome.nodeInfo)

            // Two accounts, because a switcher with one account in it has
            // never actually switched anything.
            let people = [
                Account(
                    id: "1", username: "alice", acct: "alice", displayName: "Alice",
                    avatar: URL(string: "\(origin)/avatars/alice.png")),
                Account(
                    id: "2", username: "bob", acct: "bob", displayName: "Bob",
                    avatar: URL(string: "\(origin)/avatars/bob.png")),
            ]

            var seededAccountIDs: [UUID] = []
            for account in people {
                do {
                    let session = try await environment.addAccount(
                        instanceHost: activeHost, apiBase: apiBase, account: account,
                        capabilities: capabilities,
                        token: account.id == "2"
                            ? MockAPIServer.secondAccountToken : "mock-access-token")
                    seededAccountIDs.append(session.id)
                    rememberMockAccount(session.id)
                    // The app hides the numbers until asked; the mock server
                    // shows them. Agreeing from the start keeps the first
                    // refresh from flipping the setting and redrawing every
                    // row while a tour is already looking at the screen.
                    await session.updateSettings {
                        $0.showPopularityCounts = MockAPIServer.showsCountsByDefault
                        if mediaMode {
                            $0.autoplayVideo = true
                            $0.loopShorts = true
                            $0.startMuted = true
                        }
                    }
                    settleGettingStarted(for: session)
                } catch {
                    // Loud on purpose: a silent seed failure looked like a
                    // working app that happened to have no account.
                    print("MockMode: seeding failed — \(error)")
                }
            }
            // The first one added is the one to read as.
            if let first = seededAccountIDs.first {
                environment.setActiveAccount(first)
            }
        }

        @MainActor
        private static func isMockAccount(_ session: AccountSession) -> Bool {
            if knownMockAccountIDs.contains(session.id.uuidString) { return true }
            guard let accountHost = session.capabilities.apiBase.host()?.lowercased() else {
                return false
            }
            return accountHost == host.lowercased()
        }

        private static var knownMockAccountIDs: Set<String> {
            Set(AppGroup.defaults.stringArray(forKey: mockAccountIDsKey) ?? [])
        }

        private static func rememberMockAccount(_ id: UUID) {
            var ids = knownMockAccountIDs
            ids.insert(id.uuidString)
            AppGroup.defaults.set(Array(ids), forKey: mockAccountIDsKey)
        }

        private static func forgetMockAccount(_ id: UUID) {
            var ids = knownMockAccountIDs
            ids.remove(id.uuidString)
            AppGroup.defaults.set(Array(ids), forKey: mockAccountIDsKey)
        }

        /// The seeded accounts follow people, and the flow would not offer
        /// itself to them anyway; recording it as done also spares every
        /// tour the profile request that decides it. `-AlohaMockFirstRun`
        /// leaves it to be decided, against an account that follows nobody.
        @MainActor
        private static func settleGettingStarted(for session: AccountSession) {
            guard !isFirstRun else { return }
            GettingStarted.markSettled(accountID: session.id)
        }
    }
#endif
