// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import AlohaNetwork
import AuthenticationServices
import SwiftUI

/// The whole of signing in: one field, one button, then the server's own web
/// login (docs/03 §8).
///
/// It used to be seven steps — two intro pages, a server step, a "found your
/// server" card, a terms sheet, a sign-in sheet with the server again, and a
/// feed choice after it. Everything those steps asked was either already
/// answered by the address or better asked later, so this asks for the
/// address and goes.
public struct SignInView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss

    @State private var model = SignInModel()
    @State private var typed: String
    @State private var isShowingRules = false
    @State private var isExplainingServers = false
    @State private var isShowingAccountHelp = false
    @State private var accountHelpDetent: PresentationDetent = .medium
    /// Where the help sheet leads once it has closed.
    @State private var afterAccountHelp: AccountHelp.Outcome?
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
        Group {
            if isSheet {
                NavigationStack {
                    screen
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
                }
            } else {
                screen
            }
        }
        .onAppear {
            if reauthenticating == nil, case .idle = model.phase { isFieldFocused = true }
        }
        .task { await startReauthenticationIfNeeded() }
        .onDisappear { WebAuthenticator.shared.cancel() }
        .sheet(isPresented: $isShowingRules) {
            NavigationStack {
                CommunityRulesView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button {
                                isShowingRules = false
                            } label: {
                                Text("Done", bundle: .module, comment: "Sheet action")
                            }
                        }
                    }
            }
            #if os(macOS)
                .frame(minWidth: 420, idealWidth: 480, minHeight: 440, idealHeight: 560)
            #endif
        }
        .sheet(isPresented: $isShowingAccountHelp, onDismiss: continueAfterAccountHelp) {
            NavigationStack {
                AccountHelp(directory: environment.directory, detent: $accountHelpDetent) {
                    afterAccountHelp = $0
                    isShowingAccountHelp = false
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            isShowingAccountHelp = false
                        } label: {
                            Text("Done", bundle: .module, comment: "Sheet action")
                        }
                    }
                }
            }
            #if os(macOS)
                .frame(minWidth: 420, idealWidth: 480, minHeight: 440, idealHeight: 600)
            #elseif os(iOS)
                .presentationDetents([.medium, .large], selection: $accountHelpDetent)
            #endif
        }
    }

    private var title: Text {
        reauthenticating == nil
            ? Text("Add account", bundle: .module, comment: "Sign-in screen title")
            : Text(
                "Sign in again", bundle: .module,
                comment: "Sign-in screen title when renewing an account")
    }

    // MARK: - The screen

    /// A centred column with room around it. Exactly one thing on it is
    /// prominent — Continue — and everything else is small, muted text.
    private var screen: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: AlohaMetrics.space5) {
                    header
                    form
                    footer
                }
                .frame(maxWidth: 360)
                .padding(.horizontal, AlohaMetrics.space5)
                .padding(.vertical, AlohaMetrics.space6)
                .frame(maxWidth: .infinity)
                .frame(minHeight: geometry.size.height, alignment: .center)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            // Unavailable on visionOS, where there is no keyboard over the
            // content to dismiss.
            #if !os(visionOS)
                .scrollDismissesKeyboard(.interactively)
            #endif
        }
        .background(palette.background.ignoresSafeArea())
        .onChange(of: typed) { _, _ in
            // Editing after a failure clears its line rather than leaving a
            // stale explanation under a new address.
            if case .failed = model.phase { model.reset() }
        }
    }

    private var header: some View {
        VStack(spacing: AlohaMetrics.space3) {
            AlohaLogoMark(size: 64)
            Text("A calmer client for the social web.", bundle: .module, comment: "Sign-in tagline")
                .font(.title3.weight(.semibold))
                .foregroundStyle(palette.label)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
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
                // Where the built-in sheet could not present, the approval
                // opened in the browser instead — saying so stops this looking
                // stuck.
                Text(
                    "If approval opened in your browser, finish there and you'll come straight back.",
                    bundle: .module, comment: "Sign-in browser fallback hint"
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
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
            // The Guideline 1.2 agreement (docs/11 §1.5): Continue is the
            // agreement, and the rules are one tap away, read-only. The whole
            // line is the button — a link inside running text is too small a
            // target to tap.
            Button {
                isShowingRules = true
            } label: {
                CommunityRulesNote()
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("sign-in-community-rules")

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

            // The way on for somebody with no account anywhere yet: the
            // explanation above says what a server is, not where to find one.
            Button {
                accountHelpDetent = .medium
                isShowingAccountHelp = true
            } label: {
                Text(
                    "Don't have an account yet?", bundle: .module,
                    comment: "Sign-in help action: opens where to get an account")
            }
            .modifier(TertiaryAction())
            .accessibilityIdentifier("sign-in-no-account")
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

    /// Goes on where the help sheet pointed, after it has gone: the web login
    /// cannot open from a window that is still taking a sheet down.
    private func continueAfterAccountHelp() {
        guard let outcome = afterAccountHelp else { return }
        afterAccountHelp = nil
        switch outcome {
        case .enterAddress:
            isFieldFocused = true
        case .signIn(let domain):
            typed = domain
            submit()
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

/// Small, muted text buttons: the screen's one prominent action is Continue.
///
/// The text stays small; the target does not. A frame put on the button
/// from outside only moved its neighbours — the tappable part was still the
/// text, about 18 points tall — so the room goes on the label, inside the
/// button, where it is part of what a tap can hit.
struct TertiaryAction: ViewModifier {
    /// In the accent colour rather than muted: the first of two choices.
    var isEmphasised = false

    func body(content: Content) -> some View {
        content.buttonStyle(TertiaryButtonStyle(isEmphasised: isEmphasised))
    }
}

private struct TertiaryButtonStyle: ButtonStyle {
    let isEmphasised: Bool

    func makeBody(configuration: Configuration) -> some View {
        TertiaryButtonLabel(configuration: configuration, isEmphasised: isEmphasised)
    }
}

private struct TertiaryButtonLabel: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ButtonStyleConfiguration
    let isEmphasised: Bool

    var body: some View {
        configuration.label
            .font(.footnote)
            .foregroundStyle(isEmphasised ? palette.accent : palette.secondaryLabel)
            .opacity(configuration.isPressed || !isEnabled ? 0.55 : 1)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            #if os(iOS) || os(visionOS)
                .hoverEffect(.highlight)
            #endif
    }
}

/// "By continuing you agree to the community rules.", the label of whatever
/// opens the rules. The link inside it is only drawn: the whole line is the
/// target.
struct CommunityRulesNote: View {
    @Environment(\.alohaPalette) private var palette

    var body: some View {
        Text(
            "By continuing you agree to the \(rulesLink).",
            bundle: .module,
            comment: "Sign-in footnote; the argument is “community rules”, a link"
        )
        .font(.footnote)
        .foregroundStyle(palette.secondaryLabel)
        .multilineTextAlignment(.center)
        // The target is the label's frame, so the room goes inside it.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var rulesLink: Text {
        Text(
            "community rules", bundle: .module,
            comment: "Sign-in footnote link to the community rules"
        )
        .foregroundStyle(palette.accent)
    }
}

/// Where to get an account, for somebody who has none anywhere yet. The
/// project's own way first — the Aloha Directory, which the website points
/// newcomers to as well — and the wider fediverse second.
private struct AccountHelp: View {
    /// What the sign-in screen does once this has closed.
    enum Outcome: Equatable {
        case enterAddress
        case signIn(String)
    }

    @Environment(\.alohaPalette) private var palette
    let directory: AlohaDirectory
    @Binding var detent: PresentationDetent
    let onFinish: (Outcome) -> Void

    private static let mastodonServers = URL(string: "https://joinmastodon.org/servers")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AlohaMetrics.space3) {
                Text(
                    "Many Aloha Social servers welcome new people and offer free accounts. Find a friendly one in the Aloha Directory, create your account there, then come back and sign in.",
                    bundle: .module, comment: "Sign-in: where to get an account"
                )
                .font(.subheadline)
                .foregroundStyle(palette.label)
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 0) {
                    NavigationLink {
                        DirectoryView(directory: directory) {
                            onFinish(.signIn($0))
                        } onEnterAddress: {
                            onFinish(.enterAddress)
                        }
                        // A list wants the room of the whole screen.
                        .onAppear { detent = .large }
                    } label: {
                        Label {
                            Text(
                                "Find a server in the Aloha Directory", bundle: .module,
                                comment: "Sign-in help action: opens the list of servers")
                        } icon: {
                            Image(systemName: "house")
                        }
                    }
                    .modifier(TertiaryAction(isEmphasised: true))
                    .accessibilityIdentifier("sign-in-find-aloha-server")

                    Link(destination: Self.mastodonServers) {
                        Label {
                            Text(
                                "Find a Mastodon server", bundle: .module,
                                comment: "Sign-in help link to joinmastodon.org/servers")
                        } icon: {
                            Image(systemName: "globe")
                        }
                    }
                    .modifier(TertiaryAction())
                    .accessibilityIdentifier("sign-in-find-mastodon-server")
                }

                Text(
                    "Either works with this app. Your account lives on the server you pick, and you can move it later.",
                    bundle: .module, comment: "Sign-in: where to get an account, footnote"
                )
                .font(.footnote)
                .foregroundStyle(palette.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 420, alignment: .leading)
            .padding(AlohaMetrics.space5)
            .frame(maxWidth: .infinity)
        }
        .background(palette.background.ignoresSafeArea())
        .navigationTitle(
            Text("Get an account", bundle: .module, comment: "Sign-in help sheet title")
        )
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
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
