// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaStore
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Video only: Video mode and Shorts mode, nothing else, and search to find
/// more of it (docs/09 §5).
@main
struct AlohaSocialTVApp: App {
    @State private var model = TVModel()

    var body: some Scene {
        WindowGroup {
            TVRootView()
                .environment(model)
        }
    }
}

struct TVRootView: View {
    @Environment(TVModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        Group {
            if model.client == nil {
                TVWelcomeView()
            } else if model.isSignedOut {
                TVSignedOutView()
            } else {
                TabView {
                    Tab {
                        // The shelves' cards are navigation links, and a link
                        // with no stack around it does nothing when selected.
                        NavigationStack {
                            TVBrowseView()
                                .tvDestinations()
                        }
                    } label: {
                        Label {
                            Text("Video", comment: "tvOS tab")
                        } icon: {
                            Image(systemName: "play.rectangle")
                        }
                    }
                    Tab {
                        TVShortsView()
                    } label: {
                        Label {
                            Text("Shorts", comment: "tvOS tab")
                        } icon: {
                            Image(systemName: "play.square.stack")
                        }
                    }
                    Tab(role: .search) {
                        NavigationStack {
                            TVSearchView()
                                .tvDestinations()
                        }
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Text(notice)
                    .font(.callout)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 14)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 60)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.notice)
        .serverTint(model.serverTheme)
        .task { await model.restore() }
        .onOpenURL { url in Task { await model.open(url) } }
        .fullScreenCover(item: $model.presentedVideo) { video in
            TVPlayerView(status: video.status, startAt: video.position)
        }
    }
}

/// What a card opens: the video, and where to pick it up. Only a Continue
/// Watching card carries a position; everything else starts at the
/// beginning.
struct TVPlayback: Hashable {
    var status: Status
    var startAt: Double?
}

/// The other screens a search result opens: the videos of one person or one
/// hashtag.
enum TVRoute: Hashable {
    case account(Account)
    case hashtag(String)
}

extension View {
    /// Where the Video and Search tabs' links go.
    func tvDestinations() -> some View {
        navigationDestination(for: TVPlayback.self) { playback in
            TVPlayerView(status: playback.status, startAt: playback.startAt)
                // The player has the screen; the tab bar would only float
                // over the video.
                .toolbar(.hidden, for: .tabBar)
        }
        .navigationDestination(for: TVRoute.self) { route in
            TVFeedGridView(route: route)
        }
    }
}

/// What this is, and three ways to start, as on the other devices (docs/03
/// §8). A television has no browser: what leads to one is a code to scan.
struct TVWelcomeView: View {
    private enum Page {
        case choices, signIn, findServer, runServer
    }

    @State private var page = Page.choices

    var body: some View {
        switch page {
        case .choices:
            choices
        case .signIn:
            TVSignInView()
                .onExitCommand { page = .choices }
        case .findServer:
            link(
                "https://directory.aloha.social/",
                Text(
                    "Scan this with your phone to see servers with free accounts. Create your account on one of them, then come back here and sign in.",
                    comment: "tvOS: under a QR code to directory.aloha.social"))
        case .runServer:
            link(
                "https://aloha.social/docs/admin/",
                Text(
                    "Scan this with your phone to read how to host Aloha Social yourself.",
                    comment: "tvOS: under a QR code to the documentation"))
        }
    }

    private var choices: some View {
        VStack(spacing: 32) {
            Text("A calmer and better social network", comment: "First screen headline")
                .font(.largeTitle.weight(.bold))
            Text("A client for the social web", comment: "First screen, under the headline")
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(
                "Your account lives on a server, and all the servers are connected: from any of them you can follow and talk to people on all the others.",
                comment: "First screen explanation"
            )
            .foregroundStyle(.secondary)
            .frame(maxWidth: 1000)

            VStack(spacing: 24) {
                choice(
                    .signIn, "person.crop.circle",
                    Text("I have an account", comment: "First screen choice"),
                    Text(
                        "Sign in to your Aloha Social or Mastodon server.",
                        comment: "First screen choice, detail"))
                choice(
                    .findServer, "magnifyingglass",
                    Text("Find a server with free accounts", comment: "First screen choice"),
                    Text(
                        "No account yet? See who offers one, and pick a server you like.",
                        comment: "First screen choice, detail"))
                choice(
                    .runServer, "house",
                    Text("Run your own server", comment: "First screen choice"),
                    Text(
                        "Read how to host Aloha Social yourself.",
                        comment: "First screen choice, detail"))
            }
            .padding(.top, 16)
        }
        .multilineTextAlignment(.center)
        .padding(80)
    }

    private func choice(
        _ destination: Page, _ symbol: String, _ title: Text, _ detail: Text
    ) -> some View {
        Button {
            page = destination
        } label: {
            HStack(spacing: 24) {
                Image(systemName: symbol)
                    .font(.title2)
                    .frame(width: 60)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    title.font(.headline)
                    detail.font(.callout).opacity(0.8)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(width: 1000)
            .padding(.vertical, 12)
        }
    }

    private func link(_ address: String, _ text: Text) -> some View {
        VStack(spacing: 32) {
            QRCodeView(text: address)
                .frame(width: 320, height: 320)
            Text(verbatim: address)
                .font(.headline)
            text
                .multilineTextAlignment(.center)
                .frame(maxWidth: 900)
            Button {
                page = .choices
            } label: {
                Text("Back", comment: "tvOS: from a QR code to the first screen")
            }
        }
        .padding(80)
        .onExitCommand { page = .choices }
    }
}

/// `ASWebAuthenticationSession` does not exist on tvOS, so sign-in goes through
/// the out-of-band redirect the Social app's OAuth controller supports: the
/// authorise page opens on a phone from a QR code, and the code it shows comes
/// back here (docs/03 §7). That code is sixty mixed-case characters
/// (`ClientService::generateToken`), which nobody types with a remote — the
/// phone copies it and the iPhone's Apple TV keyboard pastes it.
struct TVSignInView: View {
    @Environment(TVModel.self) private var model

    @State private var host = ""
    @State private var code = ""
    @State private var isWorking = false

    var body: some View {
        VStack(spacing: 32) {
            Text(
                "Sign in to your server", comment: "Sign-in screen title for a first account"
            )
            .font(.largeTitle.weight(.bold))

            if model.pendingAuthorisationURL == nil {
                TextField(
                    text: $host,
                    prompt: Text(verbatim: "cloud.example.com")
                ) {
                    Text("Your server", comment: "tvOS sign-in field")
                }
                .frame(maxWidth: 600)

                Button {
                    Task {
                        isWorking = true
                        await model.beginSignIn(host: host)
                        isWorking = false
                    }
                } label: {
                    Text("Continue", comment: "tvOS sign-in action")
                }
                .disabled(host.isEmpty || isWorking)
            } else {
                VStack(spacing: 16) {
                    Text(
                        "Scan this with your phone and sign in:",
                        comment: "tvOS out-of-band instruction")
                    if let url = model.pendingAuthorisationURL {
                        QRCodeView(text: url.absoluteString)
                            .frame(width: 320, height: 320)
                        Text(url.absoluteString)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .frame(maxWidth: 900)
                    }

                    Text(
                        "Copy the code it shows, select the field below, and paste it with the keyboard that appears on your iPhone:",
                        comment: "tvOS out-of-band instruction"
                    )
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
                    TextField(
                        text: $code,
                        prompt: Text("Code", comment: "tvOS code field")
                    ) {
                        Text("Code", comment: "tvOS code field")
                    }
                    .autocorrectionDisabled()
                    .frame(maxWidth: 900)

                    HStack(spacing: 40) {
                        Button {
                            Task {
                                isWorking = true
                                await model.finishSignIn(code: code)
                                isWorking = false
                            }
                        } label: {
                            Text("Sign in", comment: "tvOS sign-in action")
                        }
                        .disabled(code.isEmpty || isWorking)

                        // Back to the server field: the address had a typo,
                        // or it was the wrong server. What was typed stays,
                        // so a typo is one edit away.
                        Button {
                            code = ""
                            model.cancelSignIn()
                        } label: {
                            Text("Use a different server", comment: "tvOS sign-in action")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red).font(.footnote)
            }
        }
        .padding(80)
    }
}

/// After a 401: the server no longer takes this sign-in. Shelves would only
/// fail one by one, so the whole app says it once.
struct TVSignedOutView: View {
    @Environment(TVModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("You're signed out", comment: "tvOS signed-out title")
            } icon: {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .foregroundStyle(.secondary)
            }
        } description: {
            Text(
                "The server no longer accepts this sign-in. Sign in again to keep watching.",
                comment: "tvOS signed-out detail")
        } actions: {
            Button {
                model.signInAgain()
            } label: {
                Text("Sign in again", comment: "tvOS signed-out action")
            }
        }
    }
}

/// The authorise URL as a QR code, drawn crisp at any size: Core Image makes
/// one module per pixel, and nearest-neighbour scaling keeps the edges hard
/// enough for a phone camera across a living room.
struct QRCodeView: View {
    let text: String

    var body: some View {
        if let image = Self.image(for: text) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .padding(16)
                .background(.white, in: .rect(cornerRadius: 12))
        }
    }

    private static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
