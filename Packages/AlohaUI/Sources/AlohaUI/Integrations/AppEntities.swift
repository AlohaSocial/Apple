// SPDX-License-Identifier: MIT

import AlohaMedia
import AlohaModels
import AlohaNetwork
import AppIntents
import CoreSpotlight
import Foundation

/// The package's intents, entities and Focus filter, declared so the app's
/// App Intents metadata includes them: code in a Swift package is otherwise
/// invisible to Shortcuts, Siri and Spotlight, however it is linked.
public struct AlohaUIAppIntents: AppIntentsPackage {
    /// The upload's Cancel intent lives with the upload, in `AlohaMedia`, so
    /// the widget extension that draws the button can name it too.
    public static var includedPackages: [any AppIntentsPackage.Type] {
        [AlohaMediaAppIntents.self]
    }
}

/// A server's id together with the account whose server it is, as an entity
/// carries it: "<account>/<id>".
///
/// A server's id alone means nothing to another account, or names another
/// post there. A Shortcut saved with an earlier build holds such an id, and
/// so does a screen that knows no account; either stands for the active
/// account, as it did then.
nonisolated struct AccountScopedID: Hashable, Sendable {
    var accountID: UUID?
    var serverID: String

    init(accountID: UUID?, serverID: String) {
        self.accountID = accountID
        self.serverID = serverID
    }

    init(_ entityID: String) {
        let parts = entityID.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, let account = UUID(uuidString: String(parts[0])) {
            self.init(accountID: account, serverID: String(parts[1]))
        } else {
            self.init(accountID: nil, serverID: entityID)
        }
    }

    var entityID: String {
        accountID.map { "\($0.uuidString)/\(serverID)" } ?? serverID
    }
}

// MARK: - Posts

/// A post, as Shortcuts and Siri can name it: "open this post", or a post
/// passed from one action to the next.
///
/// Its id is its server's id for it, which is the only one a client can look
/// a post up by, with the account that server knows (`AccountScopedID`).
public struct PostEntity: AppEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Post", comment: "App Intents type name"))
    public static let defaultQuery = PostEntityQuery()

    public let id: String
    public let author: String
    /// What Shortcuts shows and Siri reads: never the words a content
    /// warning or a warn filter covers (`PostEntity.text(of:filterWarning:)`).
    public let text: String
    public let url: URL?
    /// Behind a content warning or marked sensitive: Spotlight indexes no
    /// text of it at all.
    let isSensitive: Bool

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(author)", subtitle: "\(text)")
    }

    /// Whose post this is to act on, and its server's id for it.
    var reference: AccountScopedID { AccountScopedID(id) }

    /// - Parameters:
    ///   - accountID: the account it was read as.
    ///   - entityID: the id it was asked for by, where that is another one:
    ///     an earlier build's.
    ///   - filterWarning: the name of the warn filter that matched the post,
    ///     where one did; it is said in place of the post.
    init(
        _ status: Status, accountID: UUID, entityID: String? = nil, filterWarning: String? = nil
    ) {
        let target = status.displayed
        self.id =
            entityID ?? AccountScopedID(accountID: accountID, serverID: target.id).entityID
        self.author = target.account.bestDisplayName
        self.text = Self.text(of: status, filterWarning: filterWarning)
        self.url = target.url
        self.isSensitive = target.sensitive || !target.spoilerText.isEmpty
    }

    /// A post's words, or only its content warning where it has one — said
    /// aloud is said to the room — or only the filter's name where a warn
    /// filter matched it, as the timeline's collapsed row says it.
    nonisolated static func text(of status: Status, filterWarning: String? = nil) -> String {
        let target = status.displayed
        if let filterWarning { return FilterEvaluator.filteredLabel(filterWarning) }
        guard target.spoilerText.isEmpty else {
            return String(
                localized: "Content warning: \(target.spoilerText)",
                bundle: .module, comment: "Siri reads a post's content warning instead of the post")
        }
        return IntentText.plain(target.content)
    }
}

/// Indexed, so Spotlight and Siri can find a bookmarked or own post as the
/// post it is rather than as a link (`SpotlightIndexer` associates each item
/// it indexes with its entity).
extension PostEntity: IndexedEntity {
    public var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = author
        attributes.contentDescription = isSensitive ? nil : text
        attributes.contentURL = url
        return attributes
    }
}

public struct PostEntityQuery: EntityStringQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [PostEntity] {
        var found: [PostEntity] = []
        for id in identifiers {
            let reference = AccountScopedID(id)
            guard let context = await IntentContext.current(accountID: reference.accountID)
            else {
                // One of an account that has gone is only missing; with no
                // account at all there is nothing to look anything up with.
                if reference.accountID == nil { throw IntentError.noAccount }
                continue
            }
            if let status = try? await context.client.decode(
                Status.self, from: Endpoint.statuses.status(reference.serverID))
            {
                found.append(PostEntity(status, accountID: context.accountID, entityID: id))
            }
        }
        return found
    }

    /// What a person chose to keep is what they are likely to ask for.
    public func suggestedEntities() async throws -> [PostEntity] {
        guard let context = await IntentContext.current() else { throw IntentError.noAccount }
        let bookmarks = try await context.client.decode(
            LossyArray<Status>.self, from: Endpoint.timelines.timeline(.bookmarks, limit: 20))
        return bookmarks.elements.map { PostEntity($0, accountID: context.accountID) }
    }

    public func entities(matching string: String) async throws -> [PostEntity] {
        guard let context = await IntentContext.current() else { throw IntentError.noAccount }
        let results = try await context.client.decode(
            SearchResults.self,
            from: Endpoint.search.search(string, type: "statuses", limit: 20))
        // Filtered as the app's search is, in the public context.
        return context.entities(results.statuses, in: .public)
    }
}

// MARK: - People

/// Somebody on the fediverse, as one account's server knows them; the id
/// says which (`AccountScopedID`).
public struct PersonEntity: AppEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Person", comment: "App Intents type name"))
    public static let defaultQuery = PersonEntityQuery()

    public let id: String
    public let name: String
    public let handle: String

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "@\(handle)")
    }

    /// Whose server knows them, and its id for them.
    var reference: AccountScopedID { AccountScopedID(id) }

    init(_ account: Account, accountID: UUID, entityID: String? = nil) {
        self.id =
            entityID ?? AccountScopedID(accountID: accountID, serverID: account.id).entityID
        self.name = account.bestDisplayName
        self.handle = account.acct
    }
}

public struct PersonEntityQuery: EntityStringQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [PersonEntity] {
        var found: [PersonEntity] = []
        for id in identifiers {
            let reference = AccountScopedID(id)
            guard let context = await IntentContext.current(accountID: reference.accountID)
            else {
                if reference.accountID == nil { throw IntentError.noAccount }
                continue
            }
            if let account = try? await context.client.decode(
                Account.self, from: Endpoint.accounts.account(reference.serverID))
            {
                found.append(PersonEntity(account, accountID: context.accountID, entityID: id))
            }
        }
        return found
    }

    /// The people you follow: the ones you are most likely to mean.
    public func suggestedEntities() async throws -> [PersonEntity] {
        guard let context = await IntentContext.current() else { throw IntentError.noAccount }
        let following = try await context.client.decode(
            LossyArray<Account>.self,
            from: Endpoint.accounts.following(context.serverAccountID, limit: 40))
        return following.elements.map { PersonEntity($0, accountID: context.accountID) }
    }

    public func entities(matching string: String) async throws -> [PersonEntity] {
        guard let context = await IntentContext.current() else { throw IntentError.noAccount }
        let results = try await context.client.decode(
            SearchResults.self,
            from: Endpoint.search.search(string, type: "accounts", limit: 20))
        return results.accounts.map { PersonEntity($0, accountID: context.accountID) }
    }
}

// MARK: - Intents that use them

public struct OpenPostIntent: AppIntent {
    public static let title = LocalizedStringResource(
        "Open a post in Aloha Social", comment: "App Intent title")
    public static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("Post", comment: "App Intent parameter"))
    public var post: PostEntity

    public init() {}

    public func perform() async throws -> some IntentResult {
        let post = post.reference
        try await IntentNavigation.request(
            .thread(statusID: post.serverID), accountID: post.accountID)
        return .result()
    }
}

public struct OpenProfileIntent: AppIntent {
    public static let title = LocalizedStringResource(
        "Open a profile in Aloha Social", comment: "App Intent title")
    public static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("Person", comment: "App Intent parameter"))
    public var person: PersonEntity

    public init() {}

    public func perform() async throws -> some IntentResult {
        let person = person.reference
        try await IntentNavigation.request(
            .profile(accountID: person.serverID), accountID: person.accountID)
        return .result()
    }
}

/// Status HTML, as one line of plain text for a Shortcuts row. Pure, and
/// used from entity initialisers the system runs off the main actor.
nonisolated enum IntentText {
    static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
