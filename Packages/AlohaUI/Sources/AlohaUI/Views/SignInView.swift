// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import AuthenticationServices
import SwiftUI

/// The first screen, and the way to every further account (docs/03 §8).
///
/// A new person is told what this is and offered three ways to start: an
/// account they have, a server with free accounts, or a server of their own.
/// Signing in itself is one field, one button, then the server's own web
/// login, and that field is where "add account" and "sign in again" begin.
public struct SignInView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var model = SignInModel()
    @State private var finder = ServerFinder()
    @State private var typed: String
    @State private var path: [Page] = []
    @State private var isExplainingServers = false
    @FocusState private var isFieldFocused: Bool
    /// The account this attempt renews, when it is "sign in again" rather
    /// than "add account".
    private let reauthenticating: Reauthentication?
    /// The first-run screen is the window's root, not a sheet: no title bar,
    /// nothing to cancel back to.
    private let isSheet: Bool
    /// The web step starts by itself once, when the server has answered; a
    /// cancelled or failed attempt waits for the person after that.
    @State private var hasStartedReauthentication = false

    /// What can be opened from the first page.
    enum Page: Hashable {
        case signIn
        case find
        case server(DirectoryServer)
    }

    /// An account already on this device whose sign-in has expired: who it
    /// is, and where it signed in.
    public struct Reauthentication: Sendable, Hashable {
        public var handle: String
        public var host: String
        public var apiBase: URL

        public init(handle: String, host: String, apiBase: URL) {
            self.handle = handle
            self.host = host
            self.apiBase = apiBase
        }
    }

    /// With `reauthenticating`, the screen goes straight to the account's own
    /// server and on to its approval page: the person has told the app where
    /// they sign in once already, and an expired token is no reason to ask
    /// again. Signing in to the same account there renews it in place
    /// (`AppEnvironment.addAccount`), with its drafts and cache untouched.
    public init(isSheet: Bool = true, reauthenticating: Reauthentication? = nil) {
        _typed = State(initialValue: reauthenticating?.host ?? "")
        self.isSheet = isSheet
        self.reauthenticating = reauthenticating
    }

    public var body: some View {
        NavigationStack(path: $path) {
            first
                .navigationDestination(for: Page.self, destination: destination)
        }
        .task { await startReauthenticationIfNeeded() }
        .onDisappear { WebAuthenticator.shared.cancel() }
        .onChange(of: typed) { _, _ in
            // Editing after a failure clears its line rather than leaving a
            // stale explanation under a new address.
            if case .failed = model.phase { model.reset() }
        }
    }

    @ViewBuilder
    private var first: some View {
        if isSheet {
            signInPage
                .navigationTitle(title)
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Text("Cancel", bundle: .module, comment: "Sign-in")
                        }
                    }
                }
        } else {
            WelcomePage { path.append($0) }
        }
    }

    @ViewBuilder
    private func destination(_ page: Page) -> some View {
        switch page {
        case .signIn:
            signInPage
                .navigationTitle(
                    Text(
                        "Sign in to your server", bundle: .module,
                        comment: "Sign-in screen title for a first account")
                )
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                // Nothing to go back to while the browser is out.
                .navigationBarBackButtonHidden(isWorking)
        case .find:
            FindServerPage(finder: finder) { path.append(.server($0)) }
        case .server(let server):
            DirectoryServerPage(server: server, finder: finder) { createAccount(at: server) }
        }
    }

    private var title: Text {
        reauthenticating == nil
            ? Text("Add account", bundle: .module, comment: "Sign-in screen title")
            : Text(
                "Sign in again", bundle: .module,
                comment: "Sign-in screen title when renewing an account")
    }

    // MARK: - Signing in

    /// Exactly one thing on it is prominent — Continue — and everything else
    /// is small, muted text.
    private var signInPage: some View {
        CentredColumn {
            header
            form
            footer
        }
        .onAppear {
            if reauthenticating == nil, case .idle = model.phase { isFieldFocused = true }
        }
    }

    private var header: some View {
        VStack(spacing: AlohaMetrics.space3) {
            AlohaLogoMark(size: 64)
            if let reauthenticating {
                // Whose sign-in this is, so the approval page that follows is
                // not a surprise — and so it is clear nothing was lost.
                Text(
                    "Sign in as \(reauthenticating.handle) to continue. Your posts and drafts are still here.",
                    bundle: .module,
                    comment: "Sign-in again explanation; the argument is the account's handle"
                )
                .font(.subheadline)
                .foregroundStyle(palette.secondaryLabel)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(
                "Your server's own page opens in the browser. You type your login and password there, never in this app, and come straight back.",
                bundle: .module, comment: "Sign-in explanation above the server field"
            )
            .font(.subheadline)
            .foregroundStyle(palette.secondaryLabel)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            field
            if case .failed(let failure) = model.phase {
                failureLine(failure)
            }
            continueButton
                .padding(.top, AlohaMetrics.space2)
            if case .authorising = model.phase {
                waitingText
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var waitingText: Text {
        if model.isCreatingAccount {
            return Text(
                "Create your account in the browser and you'll come straight back here. If the server has to approve it first, sign in here once it is ready.",
                bundle: .module, comment: "Shown while the server's sign-up page is open")
        }
        // Where the built-in sheet could not present, the approval opened in
        // the browser instead — saying so stops this looking stuck.
        return Text(
            "If approval opened in your browser, finish there and you'll come straight back.",
            bundle: .module, comment: "Sign-in browser fallback hint")
    }

    private var field: some View {
        TextField(
            text: $typed,
            prompt: Text(
                "\(Self.exampleHost) or \(Self.exampleHandle)", bundle: .module,
                comment:
                    "Sign-in field placeholder: an example server address, or an example account address. Only “or” needs translating."
            )
        ) {
            Text("Your server", bundle: .module, comment: "Sign-in field label")
        }
        .textFieldStyle(.plain)
        .textContentType(.URL)
        .autocorrectionDisabled()
        #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
        #endif
        .submitLabel(.continue)
        .focused($isFieldFocused)
        .onSubmit(submit)
        .disabled(isWorking)
        .padding(.horizontal, AlohaMetrics.space3)
        .frame(minHeight: 44)
        .background(
            palette.surfaceRaised,
            in: RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AlohaMetrics.cornerSmall, style: .continuous)
                .strokeBorder(
                    isFailed ? palette.destructive.opacity(0.6) : palette.separator.opacity(0.6),
                    lineWidth: 0.5)
        )
        .accessibilityIdentifier("sign-in-server-field")
    }

    /// Continue, which turns into its own progress: no separate screen for
    /// "looking", the button says it is working and the field waits.
    private var continueButton: some View {
        Button(action: submit) {
            HStack(spacing: AlohaMetrics.space2) {
                if isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .tint(palette.onAccent)
                    Text(
                        "Connecting…", bundle: .module,
                        comment: "Sign-in action while finding the server")
                } else {
                    Text("Continue", bundle: .module, comment: "Sign-in action")
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.alohaProminent)
        // Return continues on a hardware keyboard: on the Mac the sheet is a
        // window, and its primary action must answer Return.
        .keyboardShortcut(.defaultAction)
        // Never disabled: a faded button fails contrast, and while working it
        // would fade the spinner with it. A tap with nothing typed goes to
        // the field, and a second tap while working is ignored (`submit`).
        .accessibilityIdentifier("sign-in-continue")
    }

    /// One short line under the field, with the field kept, and the escape
    /// hatches for a self-hoster tucked under it.
    private func failureLine(_ failure: SignInModel.Failure) -> some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space1) {
            AlohaInlineError(failure.message)
                .accessibilityIdentifier("sign-in-error")

            if let setupURL = failure.setupURL {
                Link(destination: setupURL) {
                    Text("Open in browser", bundle: .module, comment: "Account setup action")
                }
                .modifier(TertiaryAction())
            }

            if failure.offersServerSnippet {
                Button {
                    model.copyServerSnippet()
                } label: {
                    Text(
                        "Copy setup instructions for the admin",
                        bundle: .module,
                        comment: "Sign-in failure action: copies the web-server rules")
                }
                .modifier(TertiaryAction())
            }

            DisclosureGroup {
                VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
                    TextField(
                        text: $model.manualBase,
                        prompt: Text(verbatim: "https://cloud.example.com/index.php/apps/social/")
                    ) {
                        Text("API address", bundle: .module, comment: "Advanced sign-in field")
                    }
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif

                    Button {
                        Task { await connectManually() }
                    } label: {
                        Text(
                            "Use this address", bundle: .module, comment: "Advanced sign-in action")
                    }
                    .modifier(TertiaryAction())
                    .disabled(model.manualBase.isEmpty)
                }
                .padding(.top, AlohaMetrics.space1)
            } label: {
                Text("Advanced", bundle: .module, comment: "Sign-in advanced section")
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryLabel)
            }
            .tint(palette.secondaryLabel)
        }
    }

    private var footer: some View {
        VStack(spacing: AlohaMetrics.space2) {
            Text(
                "Works with Nextcloud and Mastodon servers.", bundle: .module,
                comment: "Sign-in footnote")
            CommunityRulesLine()

            Button {
                isExplainingServers = true
            } label: {
                Text("What's a server?", bundle: .module, comment: "Sign-in help action")
            }
            .modifier(TertiaryAction())
            .accessibilityIdentifier("sign-in-what-is-a-server")
            .popover(isPresented: $isExplainingServers) {
                ServerExplanation()
                    .presentationCompactAdaptation(.popover)
            }

            if reauthenticating == nil {
                Button {
                    path.append(.find)
                } label: {
                    Text(
                        "Don't have an account yet?", bundle: .module,
                        comment: "Sign-in help action: opens the servers with free accounts")
                }
                .modifier(TertiaryAction())
                .disabled(isWorking)
                .accessibilityIdentifier("sign-in-no-account")
            }
        }
        .font(.footnote)
        .foregroundStyle(palette.secondaryLabel)
        .tint(palette.accent)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The placeholder's examples: addresses, the same in every language.
    private static let exampleHost = "cloud.example.com"
    private static let exampleHandle = "@you@cloud.example.com"

    // MARK: - State

    private var trimmed: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isWorking: Bool {
        switch model.phase {
        case .probing, .found, .authorising: true
        case .idle, .failed: false
        }
    }

    private var isFailed: Bool {
        if case .failed = model.phase { return true }
        return false
    }

    // MARK: - Actions

    private func submit() {
        guard !isWorking else { return }
        guard !trimmed.isEmpty else {
            isFieldFocused = true
            return
        }
        // Continuing is agreeing to the rules the line under the button links
        // to — the agreement Guideline 1.2 asks for, made on this screen
        // instead of on a sheet of its own.
        TermsGate.recordAcceptance()
        isFieldFocused = false
        let address = trimmed
        Task {
            if let reauthenticating, address == reauthenticating.host {
                await renew(reauthenticating)
            } else {
                await model.connect(address, environment: environment) { finish() }
            }
        }
    }

    /// On the sign-in page, whatever comes of it: that is where a failure
    /// has its line, and where to sign in when the server approves the
    /// account later.
    private func createAccount(at server: DirectoryServer) {
        guard !isWorking else { return }
        TermsGate.recordAcceptance()
        typed = server.domain
        path = isSheet ? [] : [.signIn]
        Task {
            await model.createAccount(at: server, environment: environment) { finish() }
        }
    }

    /// The documented-unsupported escape hatch, then the same web step.
    private func connectManually() async {
        await model.useManualBase(environment: environment)
        guard case .found = model.phase else { return }
        await model.authorise(environment: environment) { finish() }
    }

    /// The account's server, found where it signed in last time, and then
    /// its approval page — what a typed address and Continue do, without the
    /// typing or the tap.
    private func startReauthenticationIfNeeded() async {
        guard let reauthenticating, !hasStartedReauthentication else { return }
        guard case .idle = model.phase else { return }
        hasStartedReauthentication = true
        await renew(reauthenticating)
    }

    private func renew(_ account: Reauthentication) async {
        await model.resolveKnownServer(
            apiBase: account.apiBase, host: account.host, environment: environment)
        guard case .found = model.phase else { return }
        await model.authorise(environment: environment) { finish() }
    }

    /// A sheet closes; the first-run screen is replaced by the shell as soon
    /// as the account exists, so it has nothing to do.
    private func finish() {
        if isSheet { dismiss() }
    }
}

/// What a server is, for someone who has never needed to know.
private struct ServerExplanation: View {
    @Environment(\.alohaPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: AlohaMetrics.space2) {
            Text(
                "A server is where your account lives. It can be a Nextcloud with Aloha Social, a Mastodon server, or any server that speaks the Mastodon API.",
                bundle: .module, comment: "Sign-in server explanation")
            Text(
                "Accounts are created on the server, not in this app.",
                bundle: .module, comment: "Sign-in server explanation")
        }
        .font(.footnote)
        .foregroundStyle(palette.secondaryLabel)
        .fixedSize(horizontal: false, vertical: true)
        .frame(idealWidth: 300, maxWidth: 320, alignment: .leading)
        .padding(AlohaMetrics.space4)
        .accessibilityElement(children: .combine)
    }
}
