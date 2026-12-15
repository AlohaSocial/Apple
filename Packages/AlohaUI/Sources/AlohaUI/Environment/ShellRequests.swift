// SPDX-License-Identifier: MIT

import Foundation
import Observation
import SwiftUI

/// Something asked of the app as a whole rather than of one window: a new
/// post, the story composer, a place to open, the sign-in sheet.
///
/// They arrive as notifications — from deep links, Handoff, the menu bar
/// with no window in front, the Settings window — because whoever asks has
/// no shell to call. Every shell used to answer them, so with two main
/// windows open Add Account put a sign-in sheet in both, a handed-off draft
/// opened two compose windows, and the Mini Timeline answered too. Now one
/// main window does: the one last in front (`ShellRequests`).
public enum ShellRequest: Equatable, Sendable {
    case compose(draft: String)
    case storyComposer(camera: Bool)
    case open(Route)
    case addAccount
    case signInAgain(accountID: UUID)

    /// What a link asking for a composer stands for.
    init(_ presentation: RouteResolver.Presentation) {
        switch presentation {
        case .composer: self = .compose(draft: "")
        case .storyComposer: self = .storyComposer(camera: false)
        case .storyCamera: self = .storyComposer(camera: true)
        }
    }

    /// The request a notification carries, if it carries one.
    init?(_ note: Notification) {
        switch note.name {
        case RouteResolver.composeRequested:
            self = .compose(draft: note.userInfo?["draft"] as? String ?? "")
        case RouteResolver.storyComposerRequested:
            self = .storyComposer(camera: false)
        case RouteResolver.storyCameraRequested:
            self = .storyComposer(camera: true)
        case .alohaOpenRoute:
            guard let route = note.userInfo?["route"] as? Route else { return nil }
            self = .open(route)
        case .alohaAddAccount:
            self = .addAccount
        case .alohaSignInAgain:
            guard let id = note.userInfo?[SignInAgainAction.accountIDKey] as? UUID else {
                return nil
            }
            self = .signInAgain(accountID: id)
        default:
            return nil
        }
    }

    /// The names `init?(_:)` understands, which `ShellRequests` listens for.
    static let notificationNames: [Notification.Name] = [
        RouteResolver.composeRequested, RouteResolver.storyComposerRequested,
        RouteResolver.storyCameraRequested, .alohaOpenRoute, .alohaAddAccount,
        .alohaSignInAgain,
    ]

    /// The notification that carries this request.
    var notification: Notification {
        switch self {
        case .compose(let draft):
            Notification(name: RouteResolver.composeRequested, userInfo: ["draft": draft])
        case .storyComposer(let camera):
            Notification(
                name: camera
                    ? RouteResolver.storyCameraRequested : RouteResolver.storyComposerRequested)
        case .open(let route):
            Notification(name: .alohaOpenRoute, userInfo: ["route": route])
        case .addAccount:
            Notification(name: .alohaAddAccount)
        case .signInAgain(let id):
            Notification(name: .alohaSignInAgain, userInfo: [SignInAgainAction.accountIDKey: id])
        }
    }

    /// Hands the request to the main window last in front.
    func post() {
        NotificationCenter.default.post(notification)
    }
}

/// The main windows, the one last in front first. A window opened for one
/// destination and the Mini Timeline are not in it: they take no requests.
nonisolated struct MainWindowOrder: Equatable {
    private(set) var ids: [UUID] = []

    var front: UUID? { ids.first }

    /// A window that appears goes behind the others; the first is in front
    /// because it is the only one. Coming to the front is `noteFront`.
    mutating func noteAppeared(_ id: UUID) {
        if !ids.contains(id) { ids.append(id) }
    }

    mutating func noteFront(_ id: UUID) {
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
    }

    /// Closed: the window behind it is the one in front now.
    mutating func noteGone(_ id: UUID) {
        ids.removeAll { $0 == id }
    }
}

/// Where app-wide requests wait for the main window that answers them.
///
/// A request is left here and announced; the main window last in front
/// takes it, and no other. With every main window closed — the Mac's
/// Settings window asking to add an account — it waits, and the Mac app
/// opens a main window to take it (`opensMainWindow`).
@MainActor
@Observable
public final class ShellRequests {
    /// Moves on with every request, which is what the shells watch.
    private(set) var serial = 0

    @ObservationIgnored private var pending: [(request: ShellRequest, at: Date)] = []
    @ObservationIgnored private(set) var windows = MainWindowOrder()
    /// Whether a main window has ever appeared. Before that the app is still
    /// launching, and the window on its way takes what was asked; opening a
    /// second one for it would leave two.
    @ObservationIgnored private var hasHadMainWindow = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    /// Opens a main window, where the platform can be asked for one from
    /// outside any view: the Mac app sets it (`MacWindows`).
    @ObservationIgnored public var opensMainWindow: (@MainActor () -> Void)?

    /// How long a request waits for a window. One that nothing took in that
    /// time — asked with no main window, on a platform that cannot open one
    /// here — must not pop up whenever a window next comes forward.
    static let patience: TimeInterval = 60

    init(center: NotificationCenter = .default) {
        for name in ShellRequest.notificationNames {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) {
                    [weak self] note in
                    // Posted on the main thread, by views and the app's
                    // delegates, and delivered on the main queue: the
                    // notification never leaves it.
                    nonisolated(unsafe) let note = note
                    MainActor.assumeIsolated {
                        guard let request = ShellRequest(note) else { return }
                        self?.send(request)
                    }
                })
        }
    }

    /// The main window that answers app-wide requests.
    public var frontWindowID: UUID? { windows.front }

    func send(_ request: ShellRequest, now: Date = Date()) {
        pending.append((request, now))
        serial += 1
        if windows.ids.isEmpty, hasHadMainWindow { opensMainWindow?() }
    }

    /// What is waiting, for the window in front, oldest first; nothing for
    /// any other window.
    func take(for windowID: UUID, now: Date = Date()) -> [ShellRequest] {
        guard windows.front == windowID else { return [] }
        let fresh = pending.filter { now.timeIntervalSince($0.at) < Self.patience }
        pending = []
        return fresh.map(\.request)
    }

    func noteAppeared(_ id: UUID) {
        hasHadMainWindow = true
        windows.noteAppeared(id)
    }

    func noteFront(_ id: UUID) {
        hasHadMainWindow = true
        windows.noteFront(id)
    }

    func noteGone(_ id: UUID) {
        windows.noteGone(id)
    }
}

/// Asks the shell for something from inside a window: that window's own
/// shell where it is a main window, else the main window last in front.
///
/// A view deep in a window — the avatar a link is dropped on, a trending
/// link, "Filter this post…" — used to post the app-wide notification,
/// which every window answered; and a drop on a window that is not the key
/// window then went to whichever was.
nonisolated struct ShellRequestAction: Sendable {
    let perform: @MainActor @Sendable (ShellRequest) -> Void

    @MainActor func callAsFunction(_ request: ShellRequest) { perform(request) }

    /// Outside any shell: the main window last in front.
    static let viaFrontWindow = ShellRequestAction { $0.post() }
}

extension EnvironmentValues {
    @Entry var shellRequest: ShellRequestAction = .viaFrontWindow
}
