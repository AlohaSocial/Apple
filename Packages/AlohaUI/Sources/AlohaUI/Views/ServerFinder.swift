// SPDX-License-Identifier: MIT

import AlohaModels
import AlohaNetwork
import Foundation
import Observation

/// The servers with free accounts, and what one of them says about itself.
@MainActor
@Observable
final class ServerFinder {
    enum List {
        case loading
        case loaded([DirectoryServer])
        case failed
    }

    /// What the server being looked at answered. The contact address, today's
    /// rules and whether it still takes people are its own to say; the
    /// directory's copy may be days old.
    enum Answer {
        case asking
        case silent
        case answered(ServerProbe.Outcome)
    }

    private(set) var list: List = .loading
    private(set) var answer: Answer = .asking

    /// Once per visit: coming back from a server must not shuffle the list.
    func loadIfNeeded(_ environment: AppEnvironment) async {
        if case .loaded = list { return }
        await load(environment)
    }

    func load(_ environment: AppEnvironment) async {
        list = .loading
        do {
            let servers = try await environment.directory.servers()
            list = .loaded(
                servers.offer(
                    language: Locale.current.language.languageCode?.identifier ?? "en",
                    region: Locale.current.region?.identifier ?? ""))
        } catch {
            list = .failed
        }
    }

    func look(at server: DirectoryServer, _ environment: AppEnvironment) async {
        answer = .asking
        let found = try? await ServerProbe(transport: environment.transport)
            .discover(ServerProbe.ServerAddress(host: server.domain))
        guard !Task.isCancelled else { return }
        answer = found.map(Answer.answered) ?? .silent
    }
}

extension DirectoryServer {
    static func regionName(_ code: String) -> String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }

    /// Each language by its own name, which is how people who speak it look
    /// for it.
    var languageNames: String {
        languages.map { Locale(identifier: $0).localizedString(forLanguageCode: $0) ?? $0 }
            .joined(separator: ", ")
    }

    var placesText: String {
        switch places {
        case .plenty:
            String(
                localized: "Plenty of places", bundle: .module,
                comment: "Free accounts left on a server")
        case .few:
            String(
                localized: "A few places left", bundle: .module,
                comment: "Free accounts left on a server")
        case .some:
            String(
                localized: "Places free", bundle: .module,
                comment: "Free accounts left on a server, how many is not known")
        }
    }

    var blueskyText: String {
        worksWithBluesky
            ? String(
                localized: "Works with Bluesky", bundle: .module,
                comment: "Server fact: it supports Bluesky")
            : String(
                localized: "No Bluesky", bundle: .module,
                comment: "Server fact: it does not support Bluesky")
    }

    /// One line for the list: where it is, what is spoken, who runs it,
    /// whether there is room and whether it works with Bluesky.
    var facts: String {
        var facts: [String] = []
        if !hostingRegion.isEmpty { facts.append(Self.regionName(hostingRegion)) }
        if !languages.isEmpty { facts.append(languageNames) }
        if !operatorName.isEmpty {
            facts.append(
                String(
                    localized: "run by \(operatorName)", bundle: .module,
                    comment: "One of several facts about a server; the argument is a name"))
        }
        facts.append(placesText)
        facts.append(blueskyText)
        return facts.joined(separator: " · ")
    }

    /// Who runs it, and from which country where that is not where it stands.
    var runBy: String {
        guard !operatorName.isEmpty, !operatorRegion.isEmpty, operatorRegion != hostingRegion
        else { return operatorName }
        return String(
            localized: "\(operatorName) (\(Self.regionName(operatorRegion)))", bundle: .module,
            comment: "Who runs a server, and their country")
    }

    var accountTerms: String {
        var terms = [placesText]
        if needsApproval {
            terms.append(
                String(
                    localized: "the moderators approve each new account", bundle: .module,
                    comment: "One of several facts about getting an account on a server"))
        }
        if needsEmail {
            terms.append(
                String(
                    localized: "you need an email address", bundle: .module,
                    comment: "One of several facts about getting an account on a server"))
        }
        return terms.joined(separator: " · ")
    }

    var moderationText: String {
        guard moderators > 0 else { return "" }
        var facts = [
            String(
                localized: "\(moderators) moderators", bundle: .module,
                comment: "How many people moderate a server")
        ]
        if responseHours > 0 {
            facts.append(
                String(
                    localized: "usually answer within \(responseHours) hours", bundle: .module,
                    comment: "How fast a server's moderators answer"))
        }
        return facts.joined(separator: " · ")
    }

    var storageText: String {
        guard storageMegabytes > 0 else { return "" }
        return (Int64(storageMegabytes) * 1_000_000).formatted(.byteCount(style: .file))
    }
}
