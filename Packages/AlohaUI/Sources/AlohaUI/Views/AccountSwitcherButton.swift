// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

/// Native navigation menu and checked account picker, shared across platforms.
struct AccountMenuButton: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.windowAccountID) private var windowAccountID
    @Environment(\.signInAgain) private var signInAgain
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #endif

    let session: AccountSession
    let onOpen: (Route) -> Void
    let onAddAccount: () -> Void
    var showsBrowseDestinations = true
    var showsName = false
    var usesCompactMenu = false

    var body: some View {
        Menu {
            if showsBrowseDestinations {
                Section {
                    item(
                        "Direct messages", symbol: AlohaSymbol.directMessage,
                        route: .conversations)
                } header: {
                    Text("Inbox", bundle: .module, comment: "Account menu section")
                }

                // No Activities: it is a tab or a sidebar row on every
                // platform, as in Nextcloud Social's sidebar. No Discover
                // either: on a phone it shares the Search tab, and in a narrow
                // iPad window it is one of the tabs.
                Section {
                    item("Your lists", symbol: AlohaSymbol.list, route: .lists)
                    if session.capabilities.collections {
                        item(
                            "Collections", symbol: "rectangle.stack",
                            route: .collections(accountID: nil)
                        )
                    }
                } header: {
                    Text("Explore", bundle: .module, comment: "Account menu section")
                }

            }
            Section {
                item(
                    "My profile", symbol: "person.crop.circle",
                    route: .profile(accountID: session.snapshot.serverAccountID))
                if !usesCompactMenu {
                    // Saved, Drafts and Statistics are tabs of My profile,
                    // as on the web.
                    item(
                        "Follow requests", symbol: "person.badge.clock", route: .followRequests)
                    item("Blocked and muted", symbol: "hand.raised", route: .safety)
                }
                #if os(macOS)
                    // The Mac has a Settings window (⌘,), and settings that
                    // open inside the main window are a phone's habit.
                    Button {
                        openWindow(id: AlohaWindow.settings)
                    } label: {
                        Label {
                            Text("Settings…", bundle: .module, comment: "Account menu item")
                        } icon: {
                            Image(systemName: AlohaSymbol.settings)
                        }
                    }
                #else
                    item("Settings", symbol: AlohaSymbol.settings, route: .settings)
                #endif
            } header: {
                Text("Account", bundle: .module, comment: "Account menu section")
            }

            Section {
                Picker(
                    selection: Binding(
                        get: { windowAccountID ?? session.id },
                        set: { environment.setActiveAccount($0) }
                    )
                ) {
                    ForEach(environment.sessions) { account in
                        Text(account.snapshot.bestDisplayName)
                            .accessibilityLabel(Text(account.snapshot.qualifiedHandle))
                            .tag(account.id)
                    }
                } label: {
                    Label {
                        Text("Switch account", bundle: .module, comment: "Account switcher action")
                    } icon: {
                        Image(systemName: "person.crop.circle")
                    }
                }
                .pickerStyle(.menu)
                // An expired account says so where accounts are chosen, with
                // the way back beside it — switching to it alone would only
                // show its cache under a banner.
                ForEach(environment.sessions.filter(\.needsReauthentication)) { expired in
                    Button {
                        signInAgain(expired.id)
                    } label: {
                        Label {
                            Text(
                                "Sign in again as \(expired.snapshot.bestDisplayName)",
                                bundle: .module,
                                comment: "Account menu action for an account whose sign-in expired")
                        } icon: {
                            Image(systemName: AlohaSymbol.warning)
                        }
                    }
                }
                Button(action: onAddAccount) {
                    Label {
                        Text("Add account…", bundle: .module, comment: "Account switcher action")
                    } icon: {
                        Image(systemName: "person.badge.plus")
                    }
                }
            }
        } label: {
            // The mark is 30pt; the target around it is the 44pt Apple
            // asks for, so the tap does not need aim.
            HStack(spacing: 8) {
                AvatarView(account: session.snapshot.asAccount, size: 30)
                    .accessibilityHidden(true)
                if showsName {
                    VStack(alignment: .leading) {
                        Text(session.snapshot.bestDisplayName).font(.subheadline)
                        Text(session.snapshot.qualifiedHandle).font(.caption).foregroundStyle(
                            .secondary)
                    }
                    .lineLimit(1)
                    Spacer()
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        #if os(macOS)
            // A borderless menu on the Mac is a pop-up button, which keeps a
            // label's text and drops its picture; a plain button menu draws
            // the label as it is written.
            .menuStyle(.button)
            .buttonStyle(.plain)
        #else
            .menuStyle(.borderlessButton)
        #endif
        .menuIndicator(showsName ? .visible : .hidden)
        .accessibilityLabel(accessibilityLabel)
        .help(Text("Account", bundle: .module, comment: "Account menu section"))
    }

    private var accessibilityLabel: Text {
        Text(
            "\(session.snapshot.bestDisplayName), account menu",
            bundle: .module, comment: "Accessibility label for the account drawer toggle")
    }

    private func item(
        _ title: String.LocalizationValue, symbol: String, route: Route
    ) -> some View {
        Button {
            onOpen(route)
        } label: {
            Label {
                Text(String(localized: title, bundle: .module, comment: "Account menu item"))
            } icon: {
                Image(systemName: symbol)
            }
        }
    }
}
