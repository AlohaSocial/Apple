// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

#if os(iOS) || os(visionOS)
    import UIKit
#elseif os(macOS)
    import AppKit
#endif

/// The break reminder itself: a leaf, a question, a sentence, and one button.
///
/// Calm on purpose — no red, no warning sign, nothing that sounds like a
/// telling-off. "Keep scrolling" is the only thing to do, so it is the
/// screen's ordinary prominent button, and Return, Escape and VoiceOver's
/// escape gesture all do it too. VoiceOver reads the title, which is a
/// heading, then the sentence, then the button.
struct BreakReminderView: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The limit the reminder was reached at.
    let minutes: Int
    /// Whether the screen fades itself in and out. On iPhone, iPad and
    /// Vision it is a cover presented without the slide, so the fade is the
    /// only motion; a Mac sheet has the system's own.
    var fades = true
    let onKeepScrolling: () -> Void

    @State private var isVisible = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(maxWidth: 440)
                    .padding(.horizontal, AlohaMetrics.space5)
                    .padding(.vertical, AlohaMetrics.space6)
                    // Centred while it fits; scrolls at the largest text sizes.
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(palette.background.ignoresSafeArea())
        .opacity(isVisible || !fades ? 1 : 0)
        .background {
            // Escape on a keyboard. Invisible, and not a second button to
            // VoiceOver, which has the escape gesture below instead.
            Button(action: keepScrolling) { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { keepScrolling() }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.35)) { isVisible = true }
        }
    }

    private var content: some View {
        VStack(spacing: AlohaMetrics.space5) {
            ZStack {
                Circle()
                    .fill(palette.accent.opacity(0.10))
                    .frame(width: 96, height: 96)
                Image(systemName: "leaf")
                    .font(.system(size: 38, weight: .regular))
                    .foregroundStyle(palette.accent)
                    .symbolRenderingMode(.hierarchical)
            }
            // A slight settling of the leaf; nothing but the fade under
            // Reduce Motion.
            .scaleEffect(isVisible || reduceMotion || !fades ? 1 : 0.9)
            .accessibilityHidden(true)

            VStack(spacing: AlohaMetrics.space3) {
                Text("Time for a break?", bundle: .module, comment: "Break reminder title")
                    .font(AlohaType.display)
                    .foregroundStyle(palette.label)
                    .accessibilityAddTraits(.isHeader)
                Text(
                    "You have been scrolling for \(minutes) minutes. Maybe stretch, look away from the screen for a moment, or come back later.",
                    bundle: .module,
                    comment:
                        "Break reminder text. The number is the minutes of use the server's administrator set before a break is suggested."
                )
                .font(.body)
                .foregroundStyle(palette.secondaryLabel)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            Button(action: keepScrolling) {
                Text(
                    "Keep scrolling", bundle: .module,
                    comment: "Break reminder: its only button, which closes it")
            }
            .buttonStyle(.alohaProminent)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func keepScrolling() {
        guard fades else {
            onKeepScrolling()
            return
        }
        withAnimation(.easeOut(duration: 0.2)) {
            isVisible = false
        } completion: {
            onKeepScrolling()
        }
    }
}

/// Where a window takes part in the break reminder: it reports whether it is
/// in front with an account showing, passes on its account's limit while it
/// is the front window, and — a main window, in front, with nothing else up —
/// puts the reminder up when it is due.
///
/// Nothing else up means no sheet, cover or alert in front: the reminder
/// waits for a composer, a sign-in or the first-run feed choice to close
/// rather than dismissing them, so a draft is never lost (it asks again every
/// `BreakReminder.offerInterval` until it can). On the Mac the composer is a
/// window of its own and the reminder a sheet on the main window, shown
/// while that window is the key one.
struct BreakReminderHost: ViewModifier {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
        @Environment(\.appearsActive) private var appearsActive
        @Environment(\.alohaMiniWindow) private var isMiniWindow
        @State private var isAppActive = NSApplication.shared.isActive
    #endif

    /// The window's identity, the one it also gives the sync engine.
    let sceneID: UUID
    /// The account the window shows, or `nil` before sign-in.
    let session: AccountSession?
    /// A main window, rather than one opened for a single post or profile.
    let isMainWindow: Bool

    private var reminder: BreakReminder { environment.breakReminder }

    func body(content: Content) -> some View {
        content
            .onChange(of: counts, initial: true) { _, counts in
                reminder.scene(sceneID, counts: counts)
                offer()
            }
            .onChange(of: LimitReport(isFront: isFront, minutes: limit), initial: true) {
                _, report in
                if report.isFront { reminder.setLimit(minutes: report.minutes) }
            }
            .onChange(of: reminder.offerSerial) { _, _ in offer() }
            .onDisappear { reminder.sceneDidDisappear(sceneID) }
            #if os(macOS)
                .onChange(of: appearsActive) { _, _ in offer() }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSApplication.didBecomeActiveNotification)
                ) { _ in isAppActive = true }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: NSApplication.didResignActiveNotification)
                ) { _ in isAppActive = false }
                .sheet(isPresented: isPresented) {
                    BreakReminderView(minutes: reminder.shownMinutes, fades: false) {
                        reminder.dismiss()
                    }
                    .frame(minWidth: 440, idealWidth: 520, minHeight: 380, idealHeight: 440)
                }
            #else
                .fullScreenCover(isPresented: isPresented) {
                    BreakReminderView(minutes: reminder.shownMinutes) {
                        withTransaction(\.disablesAnimations, true) { reminder.dismiss() }
                    }
                    // The screen fades in over the timeline rather than
                    // sliding up across it.
                    .presentationBackground(.clear)
                }
            #endif
    }

    /// Whether time counts in this window.
    private var counts: Bool {
        guard session != nil, !environment.isLoading else { return false }
        #if os(macOS)
            return isAppActive
        #else
            return scenePhase == .active
        #endif
    }

    /// Whether this is the window in front: the one whose account sets the
    /// limit and that shows the reminder.
    private var isFront: Bool {
        #if os(macOS)
            return isAppActive && appearsActive && !isMiniWindow && isMainWindow
        #else
            return scenePhase == .active && isMainWindow
                && (environment.frontWindowID == nil || environment.frontWindowID == sceneID)
        #endif
    }

    private var limit: Int? {
        BreakReminder.limit(forChosenMinutes: session?.settings.breakReminderMinutes)
    }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { reminder.presenter == sceneID },
            set: { isPresented in
                if !isPresented, reminder.presenter == sceneID { reminder.dismiss() }
            })
    }

    private func offer() {
        guard reminder.isDue, counts, isFront, !Self.isSomethingElseUp else { return }
        #if os(macOS)
            reminder.show(in: sceneID)
        #else
            // Without the cover's slide; the screen fades itself in.
            _ = withTransaction(\.disablesAnimations, true) { reminder.show(in: sceneID) }
        #endif
    }

    /// Whether a sheet, cover, alert or other modal screen is up in front.
    /// A deliberately broad test: the reminder would rather wait a little
    /// than take a screen's place.
    private static var isSomethingElseUp: Bool {
        #if os(iOS) || os(visionOS)
            UIApplication.shared.connectedScenes.contains { scene in
                guard let scene = scene as? UIWindowScene,
                    scene.activationState == .foregroundActive
                else { return false }
                return scene.windows.contains {
                    $0.isKeyWindow && $0.rootViewController?.presentedViewController != nil
                }
            }
        #elseif os(macOS)
            NSApplication.shared.modalWindow != nil
                || NSApplication.shared.keyWindow?.attachedSheet != nil
        #else
            false
        #endif
    }

    private struct LimitReport: Equatable {
        var isFront: Bool
        var minutes: Int?
    }
}
