// SPDX-License-Identifier: MIT

import Foundation
import Testing

@testable import AlohaUI

/// App-wide requests — compose, open a place, add an account — are answered
/// by one main window: the one last in front (docs/09 §2).
@Suite("Which window answers an app-wide request")
@MainActor
struct ShellRequestTests {
    private let first = UUID()
    private let second = UUID()

    private func requests() -> ShellRequests {
        // A centre of its own, so another test's notifications stay there.
        ShellRequests(center: NotificationCenter())
    }

    @Test("Each request survives the notification that carries it")
    func notificationRoundTrip() {
        let account = UUID()
        let all: [ShellRequest] = [
            .compose(draft: "A link worth sharing"), .compose(draft: ""),
            .storyComposer(camera: false), .storyComposer(camera: true),
            .open(.timeline(.home())), .addAccount, .signInAgain(accountID: account),
        ]
        for request in all {
            #expect(ShellRequest(request.notification) == request)
            #expect(ShellRequest.notificationNames.contains(request.notification.name))
        }
        #expect(ShellRequest(Notification(name: .init("something.else"))) == nil)
        // A route request without its route asks for nothing.
        #expect(ShellRequest(Notification(name: .alohaOpenRoute)) == nil)
    }

    @Test("A link asking for a composer is the same request as the menu's")
    func presentations() {
        #expect(ShellRequest(.composer) == .compose(draft: ""))
        #expect(ShellRequest(.storyComposer) == .storyComposer(camera: false))
        #expect(ShellRequest(.storyCamera) == .storyComposer(camera: true))
    }

    @Test("The window last in front is the one in front; closing it hands over")
    func windowOrder() {
        var order = MainWindowOrder()
        order.noteAppeared(first)
        #expect(order.front == first)
        // A second window appearing does not take over until it comes forward.
        order.noteAppeared(second)
        #expect(order.front == first)
        order.noteFront(second)
        #expect(order.front == second)
        order.noteFront(first)
        #expect(order.front == first)
        order.noteGone(first)
        #expect(order.front == second)
        order.noteGone(second)
        #expect(order.front == nil)
    }

    @Test("Only the window in front takes a request, and only once")
    func onlyTheFrontTakes() {
        let requests = requests()
        requests.noteAppeared(first)
        requests.noteFront(second)

        requests.send(.addAccount)

        // Two windows used to put up two sign-in sheets.
        #expect(requests.take(for: first).isEmpty)
        #expect(requests.take(for: second) == [.addAccount])
        #expect(requests.take(for: second).isEmpty)
    }

    @Test("A request arriving by notification waits for the window in front")
    func notificationsAreQueued() {
        let center = NotificationCenter()
        let requests = ShellRequests(center: center)
        requests.noteFront(first)

        center.post(ShellRequest.compose(draft: "Handed off").notification)

        #expect(requests.take(for: first) == [.compose(draft: "Handed off")])
    }

    @Test("With every main window closed, one is opened to take the request")
    func opensAWindowWhenNoneIsOpen() {
        let requests = requests()
        var opened = 0
        requests.opensMainWindow = { opened += 1 }
        requests.noteFront(first)
        requests.noteGone(first)

        requests.send(.signInAgain(accountID: UUID()))
        #expect(opened == 1)

        // The window that opens takes it as it appears.
        requests.noteAppeared(second)
        #expect(requests.take(for: second).count == 1)
    }

    @Test("At launch the window on its way takes the request; no second one opens")
    func noSecondWindowAtLaunch() {
        let requests = requests()
        var opened = 0
        requests.opensMainWindow = { opened += 1 }

        requests.send(.compose(draft: "From a service"))

        #expect(opened == 0)
        requests.noteAppeared(first)
        #expect(requests.take(for: first) == [.compose(draft: "From a service")])
    }

    @Test("A request nothing took for a minute does not pop up later")
    func staleRequestsAreDropped() {
        let requests = requests()
        let then = Date(timeIntervalSince1970: 1_000_000)
        requests.send(.addAccount, now: then)
        requests.noteFront(first)

        let later = then.addingTimeInterval(ShellRequests.patience + 1)
        #expect(requests.take(for: first, now: later).isEmpty)
    }

    @Test("While a window is open, nothing else is opened for a request")
    func noWindowOpenedWhileOneIsOpen() {
        let requests = requests()
        var opened = 0
        requests.opensMainWindow = { opened += 1 }
        requests.noteFront(first)

        requests.send(.open(.timeline(.home())))

        #expect(opened == 0)
    }
}
