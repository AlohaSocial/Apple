// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation

/// One server of the Aloha Directory's list. What the directory leaves out is
/// empty.
public struct DirectoryServer: Decodable, Sendable, Hashable, Identifiable {
    public var domain: String
    public var name: String
    public var summary: String
    public var longDescription: String
    public var languages: [String]
    /// Region codes: where the server stands, and where who runs it sits.
    public var hostingRegion: String
    public var operatorRegion: String
    public var operatorName: String
    public var operatorWebsite: URL?
    public var moderators: Int
    public var responseHours: Int
    public var termsURL: URL?
    public var privacyURL: URL?
    public var rules: [String]
    public var minimumAge: Int
    public var storageMegabytes: Int
    public var needsApproval: Bool
    public var needsEmail: Bool
    /// Whether it supports Bluesky; an entry that does not say so does not.
    public var worksWithBluesky: Bool
    var signUpState: String
    var capacity: String
    var state: String
    /// How large this server's share of the newcomers is to be.
    var share: Double

    public var id: String { domain }

    public enum Places: Sendable {
        case plenty, few, some
    }

    public var places: Places {
        switch capacity {
        case "plenty": .plenty
        case "few": .few
        default: .some
        }
    }

    /// Whether a newcomer can get a free account there.
    public var isOpen: Bool {
        signUpState == "open" && capacity != "full" && state != "full"
    }

    /// Whether `language` ("de") is one of its languages.
    public func speaks(_ language: String) -> Bool {
        languages.contains { code in
            code.lowercased().prefix { $0 != "-" } == language.lowercased()
        }
    }

    private enum CodingKeys: String, CodingKey {
        case domain, name, description, languages, region, `operator`, moderation, rules
        case signup, account, atproto, state, weight, balance
        case longDescription = "long_description"
        case termsURL = "terms_url"
        case privacyURL = "privacy_url"
        case minimumAge = "min_age"
    }

    private struct Region: Decodable {
        var hosting: String?
        var operatorSeat: String?
        enum CodingKeys: String, CodingKey {
            case hosting
            case operatorSeat = "operator_seat"
        }
    }

    private struct Operator: Decodable {
        var name: String?
        @LenientURL var website: URL?
    }

    private struct Moderation: Decodable {
        var moderators: Int?
        var responseHours: Int?
        enum CodingKeys: String, CodingKey {
            case moderators
            case responseHours = "response_hours"
        }
    }

    private struct SignUp: Decodable {
        var mode: String?
        var emailRequired: Bool?
        var state: String?
        var capacity: String?
        enum CodingKeys: String, CodingKey {
            case mode, state, capacity
            case emailRequired = "email_required"
        }
    }

    private struct Space: Decodable {
        var storageMegabytes: Int?
        enum CodingKeys: String, CodingKey { case storageMegabytes = "storage_mb" }
    }

    private struct Bluesky: Decodable {
        var enabled: Bool?
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let domain = try values.decode(String.self, forKey: .domain).lowercased()
        // The domain becomes an address the app opens, so it has to be a host
        // name and nothing else: no path, port, user, other script or IP
        // address, whose last part is a number.
        guard
            domain.wholeMatch(of: /([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]([a-z0-9-]*[a-z0-9])?/)
                != nil
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .domain, in: values, debugDescription: "not a host name")
        }
        func text(_ key: CodingKeys) throws -> String {
            try values.decodeIfPresent(String.self, forKey: key) ?? ""
        }
        func page(_ key: CodingKeys) throws -> URL? {
            Self.webPage(try values.decodeIfPresent(LenientURL.self, forKey: key)?.wrappedValue)
        }

        self.domain = domain
        let name = try text(.name)
        self.name = name.isEmpty ? domain : name
        summary = try text(.description)
        longDescription = try text(.longDescription)
        languages = try values.decodeIfPresent([String].self, forKey: .languages) ?? []
        let region = try values.decodeIfPresent(Region.self, forKey: .region)
        hostingRegion = region?.hosting ?? ""
        operatorRegion = region?.operatorSeat ?? ""
        let `operator` = try values.decodeIfPresent(Operator.self, forKey: .operator)
        operatorName = `operator`?.name ?? ""
        operatorWebsite = Self.webPage(`operator`?.website)
        let moderation = try values.decodeIfPresent(Moderation.self, forKey: .moderation)
        moderators = moderation?.moderators ?? 0
        responseHours = moderation?.responseHours ?? 0
        termsURL = try page(.termsURL)
        privacyURL = try page(.privacyURL)
        rules = try values.decodeIfPresent([String].self, forKey: .rules) ?? []
        minimumAge = try values.decodeIfPresent(Int.self, forKey: .minimumAge) ?? 0
        let space = try values.decodeIfPresent(Space.self, forKey: .account)
        storageMegabytes = space?.storageMegabytes ?? 0
        let signUp = try values.decodeIfPresent(SignUp.self, forKey: .signup)
        needsApproval = signUp?.mode == "approval"
        needsEmail = signUp?.emailRequired ?? false
        worksWithBluesky =
            try values.decodeIfPresent(Bluesky.self, forKey: .atproto)?.enabled ?? false
        signUpState = signUp?.state ?? ""
        capacity = signUp?.capacity ?? ""
        state = try text(.state)
        let weight = try values.decodeIfPresent(Double.self, forKey: .weight) ?? 1
        let balance = try values.decodeIfPresent(Double.self, forKey: .balance) ?? 1
        share = (weight > 0 ? weight : 1) * (balance > 0 ? balance : 1)
    }

    /// `url` if it is a web page over https: the directory's word is no
    /// reason to open anything else.
    private static func webPage(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", url.host() != nil else { return nil }
        return url
    }
}

/// The directory's list, its signature already checked.
public struct ServerList: Sendable {
    public var serial: Int
    public var issuedAt: Date
    public var servers: [DirectoryServer]

    /// The servers with free accounts in the order to show them: those that
    /// speak `language` first, featured ones before the rest, and by chance
    /// within that, so that newcomers spread over the servers. The chance
    /// follows the directory's weights and favours servers in `region`.
    public func offer(
        language: String, region: String,
        using generator: inout some RandomNumberGenerator
    ) -> [DirectoryServer] {
        var ranked: [(server: DirectoryServer, group: Int, draw: Double)] = []
        for server in servers where server.isOpen {
            let group =
                (server.speaks(language) ? 0 : 2) + (server.state == "featured" ? 0 : 1)
            let isNear =
                !region.isEmpty
                && server.hostingRegion.caseInsensitiveCompare(region) == .orderedSame
            let chance = Double.random(in: 0..<1, using: &generator)
            ranked.append((server, group, pow(chance, 1 / (server.share * (isNear ? 2 : 1)))))
        }
        ranked.sort { $0.group != $1.group ? $0.group < $1.group : $0.draw > $1.draw }
        return ranked.map(\.server)
    }

    public func offer(language: String, region: String) -> [DirectoryServer] {
        var generator = SystemRandomNumberGenerator()
        return offer(language: language, region: region, using: &generator)
    }
}
