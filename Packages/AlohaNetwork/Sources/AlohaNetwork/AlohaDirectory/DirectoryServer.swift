// SPDX-License-Identifier: MIT

import AlohaModels
import Foundation

/// One server of the Aloha Directory's `servers.json`, reduced to what the
/// app shows.
///
/// The signature says the directory published the entry, not that the server
/// told the truth in it: every text in here was written by a stranger. It is
/// plain text with its length capped and its invisible control characters
/// taken out, links are https or absent, and an entry whose `domain` is not a
/// plain host name is no entry at all.
public struct DirectoryServer: Sendable, Hashable, Identifiable {
    /// How somebody gets an account there.
    public enum SignupMode: String, Sendable, Hashable {
        case open, approval
    }

    /// How many free accounts are left.
    public enum Capacity: String, Sendable, Hashable {
        case plenty
        /// `some` in the list, which in Swift is any optional with a value.
        case available = "some"
        case few, full
    }

    public var domain: String
    public var name: String
    public var summary: String
    public var longDescription: String
    /// Language tags, as the server lists them: `de`, `pt-BR`.
    public var languages: [String]
    /// Where the server is hosted, as an ISO 3166 code.
    public var country: String?
    public var operatorName: String?
    public var minimumAge: Int?
    public var termsURL: URL?
    public var privacyURL: URL?
    /// Nil when the list says something this version does not know.
    public var signupMode: SignupMode?
    public var isSignupOpen: Bool
    public var capacity: Capacity?
    /// Only a plain `true` in the list counts; a missing answer is a no.
    public var supportsBluesky: Bool
    public var isFeatured: Bool
    public var weight: Double
    public var balance: Double

    public var id: String { domain }

    /// Whether somebody new can get an account there now.
    public var canBeJoined: Bool { isSignupOpen && capacity != .full }

    public init(
        domain: String, name: String, summary: String = "", longDescription: String = "",
        languages: [String] = [], country: String? = nil, operatorName: String? = nil,
        minimumAge: Int? = nil, termsURL: URL? = nil, privacyURL: URL? = nil,
        signupMode: SignupMode? = .open, isSignupOpen: Bool = true, capacity: Capacity? = .plenty,
        supportsBluesky: Bool = false, isFeatured: Bool = false, weight: Double = 1,
        balance: Double = 1
    ) {
        self.domain = domain
        self.name = name
        self.summary = summary
        self.longDescription = longDescription
        self.languages = languages
        self.country = country
        self.operatorName = operatorName
        self.minimumAge = minimumAge
        self.termsURL = termsURL
        self.privacyURL = privacyURL
        self.signupMode = signupMode
        self.isSignupOpen = isSignupOpen
        self.capacity = capacity
        self.supportsBluesky = supportsBluesky
        self.isFeatured = isFeatured
        self.weight = weight
        self.balance = balance
    }
}

// MARK: - Order

extension DirectoryServer {
    /// The order people see: servers that can be joined now, then those that
    /// share `language`, then featured ones, then the directory's own
    /// `weight * balance`, then the name.
    public static func ordered(
        _ servers: [DirectoryServer], language: String?
    ) -> [DirectoryServer] {
        let wanted = language.map(primaryLanguage)
        return servers.sorted { left, right in
            if left.canBeJoined != right.canBeJoined { return left.canBeJoined }
            let (leftShares, rightShares) = (left.speaks(wanted), right.speaks(wanted))
            if leftShares != rightShares { return leftShares }
            if left.isFeatured != right.isFeatured { return left.isFeatured }
            let (leftScore, rightScore) = (left.weight * left.balance, right.weight * right.balance)
            if leftScore != rightScore { return leftScore > rightScore }
            let names = left.name.localizedStandardCompare(right.name)
            if names != .orderedSame { return names == .orderedAscending }
            return left.domain < right.domain
        }
    }

    private func speaks(_ language: String?) -> Bool {
        guard let language else { return false }
        return languages.contains { Self.primaryLanguage($0) == language }
    }

    /// `de` of `de-AT` and `de_AT`.
    private static func primaryLanguage(_ tag: String) -> String {
        String(tag.prefix { $0 != "-" && $0 != "_" }).lowercased()
    }
}

// MARK: - Reading an entry

extension DirectoryServer: Decodable {
    private enum CodingKeys: String, CodingKey {
        case domain, name, description, languages, region, signup, atproto, state, weight, balance
        case longDescription = "long_description"
        case operatedBy = "operator"
        case termsURL = "terms_url"
        case privacyURL = "privacy_url"
        case minimumAge = "min_age"
    }

    private struct Region: Decodable { var hosting: String? }
    private struct Operator: Decodable { var name: String? }
    private struct Bluesky: Decodable { var enabled: Bool? }
    private struct Signup: Decodable {
        var mode: String?
        var state: String?
        var capacity: String?
    }

    /// Fails only without a usable `domain`. Any other field that is missing,
    /// or not what the list promises, is left out by itself.
    public init(from decoder: any Decoder) throws {
        let entry = try decoder.container(keyedBy: CodingKeys.self)
        func optional<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            (try? entry.decodeIfPresent(type, forKey: key)) ?? nil
        }

        let typed = try entry.decode(String.self, forKey: .domain)
        guard let domain = Self.hostName(typed) else {
            throw DecodingError.dataCorruptedError(
                forKey: .domain, in: entry, debugDescription: "not a plain host name")
        }
        let name = Self.line(optional(String.self, .name), limit: 60)
        let signup = optional(Signup.self, .signup)
        let state = optional(String.self, .state)
        let operatedBy = Self.line(optional(Operator.self, .operatedBy)?.name, limit: 100)

        self.init(
            domain: domain,
            name: name.isEmpty ? domain : name,
            summary: Self.line(optional(String.self, .description), limit: 300),
            longDescription: Self.paragraphs(
                optional(String.self, .longDescription), limit: 2000),
            languages: Self.languageTags(
                optional(LossyArray<String>.self, .languages)?.elements ?? []),
            country: optional(Region.self, .region)?.hosting.flatMap(Self.countryCode),
            operatorName: operatedBy.isEmpty ? nil : operatedBy,
            minimumAge: optional(Int.self, .minimumAge).flatMap {
                (1...120).contains($0) ? $0 : nil
            },
            termsURL: optional(String.self, .termsURL).flatMap(Self.secureURL),
            privacyURL: optional(String.self, .privacyURL).flatMap(Self.secureURL),
            signupMode: signup?.mode.flatMap(SignupMode.init(rawValue:)),
            isSignupOpen: signup?.state == "open",
            capacity: state == "full" ? .full : signup?.capacity.flatMap(Capacity.init(rawValue:)),
            supportsBluesky: optional(Bluesky.self, .atproto)?.enabled == true,
            isFeatured: state == "featured",
            weight: min(max(optional(Double.self, .weight) ?? 1, 0.5), 2),
            balance: min(max(optional(Double.self, .balance) ?? 1, 0.25), 1))
    }

    /// `text` when it is a plain public host name: ASCII labels with a dot
    /// between them, no scheme, port, path, credentials or IP address.
    static func hostName(_ text: String) -> String? {
        let host = text.lowercased()
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2,
            labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && !label.hasPrefix("-")
                    && !label.hasSuffix("-")
                    && label.utf8.allSatisfy {
                        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0)
                            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
                            || $0 == UInt8(ascii: "-")
                    }
            }),
            // A top-level domain is never a number; the end of an IP address is.
            let last = labels.last, last.contains(where: \.isLetter)
        else { return nil }
        return host
    }

    /// `text` as a link, when it is https to a named host and carries no
    /// credentials.
    static func secureURL(_ text: String) -> URL? {
        guard text.utf8.count <= 2000, let url = URL(string: text),
            url.scheme?.lowercased() == "https", let host = url.host(), !host.isEmpty,
            url.user() == nil, url.password() == nil
        else { return nil }
        return url
    }

    private static func languageTags(_ raw: [String]) -> [String] {
        var tags: [String] = []
        for tag in raw.prefix(20) where !tags.contains(tag) {
            guard tag.wholeMatch(of: /[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,3}/) != nil else {
                continue
            }
            tags.append(tag)
        }
        return tags
    }

    private static func countryCode(_ raw: String) -> String? {
        raw.wholeMatch(of: /[A-Z]{2}/) == nil ? nil : raw
    }

    /// One line of plain text.
    static func line(_ raw: String?, limit: Int) -> String {
        let words = plain(raw, limit: limit).split(whereSeparator: \.isWhitespace)
        return capped(words.joined(separator: " "), limit: limit)
    }

    /// Plain text that keeps its paragraphs, with no more than one empty line
    /// between them.
    static func paragraphs(_ raw: String?, limit: Int) -> String {
        var lines: [String] = []
        for part in plain(raw, limit: limit).split(
            omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        {
            let line = part.trimmingCharacters(in: .whitespaces)
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return capped(lines.joined(separator: "\n"), limit: limit)
    }

    /// Without control and formatting characters, which can turn the reading
    /// direction of everything after them around. The two joiners stay: emoji
    /// and several scripts are spelled with them. Counted in scalars first,
    /// because one character can carry any number of accents.
    private static func plain(_ raw: String?, limit: Int) -> String {
        guard let raw else { return "" }
        var text = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars.prefix(limit * 3) {
            switch scalar.properties.generalCategory {
            case .control:
                if scalar.properties.isWhitespace { text.append(scalar) }
            case .format:
                if scalar == "\u{200C}" || scalar == "\u{200D}" { text.append(scalar) }
            case .privateUse, .surrogate, .unassigned:
                continue
            default:
                text.append(scalar)
            }
        }
        return String(text)
    }

    private static func capped(_ text: String, limit: Int) -> String {
        text.count > limit ? text.prefix(limit - 1) + "…" : text
    }
}
