// SPDX-License-Identifier: MIT

import AlohaNetwork
import Foundation

/// What the list says about a server, in words. Every state is spelled out:
/// none is left to a colour or a symbol.
extension DirectoryServer {
    var blueskyText: String {
        supportsBluesky
            ? String(
                localized: "Works with Bluesky", bundle: .module,
                comment: "Aloha Directory: a server that supports Bluesky, and the filter for them")
            : String(
                localized: "No Bluesky", bundle: .module,
                comment: "Aloha Directory: a server that does not support Bluesky")
    }

    /// How to join and how many places are left: "Open sign-up · Full".
    var joiningText: String {
        [signupText, capacityText].compactMap(\.self).joined(separator: " · ")
    }

    private var signupText: String? {
        // A full server is closed for that reason, which the places say.
        if !isSignupOpen, capacity != .full {
            return String(
                localized: "Closed to new accounts", bundle: .module,
                comment: "Aloha Directory: a server that takes no new accounts")
        }
        switch signupMode {
        case .open:
            return String(
                localized: "Open sign-up", bundle: .module,
                comment: "Aloha Directory: anybody can create an account")
        case .approval:
            return String(
                localized: "Sign-up with approval", bundle: .module,
                comment: "Aloha Directory: the server's team approves new accounts")
        case nil:
            return nil
        }
    }

    private var capacityText: String? {
        // Places nobody can take are not worth announcing.
        guard isSignupOpen || capacity == .full else { return nil }
        switch capacity {
        case .plenty:
            return String(
                localized: "Plenty of places", bundle: .module,
                comment: "Aloha Directory: 100 or more free accounts")
        case .available:
            return String(
                localized: "Places available", bundle: .module,
                comment: "Aloha Directory: 20 to 99 free accounts")
        case .few:
            return String(
                localized: "A few places left", bundle: .module,
                comment: "Aloha Directory: fewer than 20 free accounts")
        case .full:
            return String(
                localized: "Full", bundle: .module,
                comment: "Aloha Directory: a server with no free accounts")
        case nil:
            return nil
        }
    }

    /// The languages by name, in the reader's own: "French, English".
    func languagesText(in locale: Locale = .current) -> String? {
        let names = languages.compactMap { locale.localizedString(forIdentifier: $0) }
        return names.isEmpty ? nil : names.formatted(.list(type: .and, width: .narrow))
    }

    func countryText(in locale: Locale = .current) -> String? {
        country.flatMap { locale.localizedString(forRegionCode: $0) }
    }
}

extension DirectoryModel.Refusal {
    var message: String {
        switch reason {
        case .closed:
            String(
                localized:
                    "\(server.name) takes no new accounts right now. Please choose another server.",
                bundle: .module, comment: "Aloha Directory; the argument is a server's name")
        case .unreachable:
            String(
                localized: "\(server.name) didn't answer. Try again, or choose another server.",
                bundle: .module, comment: "Aloha Directory; the argument is a server's name")
        }
    }
}

extension AlohaDirectory.LoadFailure {
    var message: String {
        switch self {
        case .unreachable:
            String(
                localized:
                    "The list of servers couldn't be loaded. Check your connection and try again.",
                bundle: .module, comment: "Aloha Directory: the list did not arrive")
        case .unverified:
            String(
                localized: "The list of servers couldn't be loaded.", bundle: .module,
                comment: "Aloha Directory: the list arrived but its signature is not valid")
        case .outdated:
            String(
                localized: "The list of servers is too old to choose from.", bundle: .module,
                comment: "Aloha Directory: the newest list is over 90 days old")
        }
    }
}
