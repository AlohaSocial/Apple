// SPDX-License-Identifier: MIT

import AlohaDesign
import AlohaModels
import SwiftUI

/// The account menu: whose account is showing, and the places that belong to
/// a person rather than to the feed.
///
/// At the foot of a sidebar it is a card (`AccountFooterCard`) — the face, the
/// name, the handle and a chevron, on glass — and the accounts themselves are
/// rows in the menu with a checkmark on the one showing, so switching is one
/// tap rather than a nested submenu. In a toolbar, where there is no room for a
/// card, it stays the face alone.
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
                            "Collections", symbol: AlohaSymbol.collections,
                            route: .collections(accountID: nil)
                        )
                    }
                } header: {
                    Text("Explore", bundle: .module, comment: "Account menu section")
                }

            }
            Section {
                item(
                    "My profile", symbol: AlohaSymbol.profile,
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

            accountsSection

            Section {
                Button(action: onAddAccount) {
                    Label {
                        Text("Add account…", bundle: .module, comment: "Account switcher action")
                    } icon: {
                        Image(systemName: "person.badge.plus")
                    }
                }
            }
        } label: {
            label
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
        .menuIndicator(.hidden)
        .accessibilityLabel(accessibilityLabel)
        .help(Text("Account", bundle: .module, comment: "Account menu section"))
    }

    @ViewBuilder
    private var label: some View {
        if showsName {
            AccountFooterCard(session: session, accountCount: environment.sessions.count)
        } else {
            // The mark is 30pt; the target around it is the 44pt Apple
            // asks for, so the tap does not need aim.
            AvatarView(account: session.snapshot.asAccount, size: 30)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
        }
    }

    /// The accounts as rows, the one showing checked.
    ///
    /// This was a `Picker` with `.menu` style inside an already-a-menu button:
    /// a submenu behind a submenu, whose label said only "Switch account" — so
    /// the account a person wanted was two taps away and never visible, and
    /// the one they were in was not marked anywhere.
    @ViewBuilder
    private var accountsSection: some View {
        let activeID = windowAccountID ?? session.id
        Section {
            ForEach(environment.sessions) { account in
                Button {
                    environment.setActiveAccount(account.id)
                } label: {
                    Label {
                        Text(account.snapshot.bestDisplayName)
                    } icon: {
                        Image(
                            systemName: account.id == activeID
                                ? "checkmark.circle.fill" : "circle")
                    }
                }
                .accessibilityLabel(
                    Text(
                        "\(account.snapshot.bestDisplayName), \(account.snapshot.qualifiedHandle)",
                        bundle: .module,
                        comment: "Accessibility label for an account row in the account menu")
                )
                .accessibilityAddTraits(account.id == activeID ? .isSelected : [])
            }
            // An expired account says so where accounts are chosen, with the
            // way back beside it — switching to it alone would only show its
            // cache under a banner.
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
        } header: {
            Text("Accounts", bundle: .module, comment: "Account menu section")
        }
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

/// Whose account this is, as a card at the foot of a sidebar.
///
/// It used to be a 30pt face and two lines of plain text against the sidebar's
/// own background, which read as an unlabelled row rather than as the control
/// that says who you are and lets you change it. On glass, with the face on a
/// ring, the name in semibold and a chevron saying it opens, it is one thing at
/// the foot of the column: a card.
struct AccountFooterCard: View {
    @Environment(\.alohaPalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let session: AccountSession
    let accountCount: Int

    var body: some View {
        HStack(spacing: AlohaMetrics.space2 + 2) {
            AvatarView(account: session.snapshot.asAccount, size: 34)
                .overlay {
                    Circle()
                        .strokeBorder(palette.separator, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(session.snapshot.bestDisplayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.label)
                Text(session.snapshot.qualifiedHandle)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryLabel)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if accountCount > 1 {
                Text(verbatim: "\(accountCount)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.secondaryLabel)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.separator.opacity(0.5), in: Capsule())
                    .accessibilityHidden(true)
            }

            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.tertiaryLabel)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, AlohaMetrics.space3)
        .padding(.vertical, AlohaMetrics.space2 + 2)
        .frame(maxWidth: .infinity)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.surfaceRaised)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.surfaceRaised.opacity(0.6))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.separator.opacity(0.6), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, AlohaMetrics.space2)
        .padding(.vertical, AlohaMetrics.space1)
    }
}
