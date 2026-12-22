// SPDX-License-Identifier: MIT

import Foundation
import Security

/// Tokens, client ids and client secrets.
///
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` is deliberate:
/// `ThisDeviceOnly` keeps tokens out of iCloud Keychain and out of an encrypted
/// backup restored onto a different device (docs/03 §5). The access group lets
/// the share extension and widgets read what the app wrote.
public struct KeychainStore: Sendable {
    public static let tokenService = "social.aloha.app.token"
    public static let clientService = "social.aloha.app.client"

    private let service: String
    private let accessGroup: String?
    private let isInMemory: Bool

    /// `inMemory` exists for one reason: an unsigned simulator build has no
    /// `application-identifier` entitlement, so every keychain call returns
    /// `errSecMissingEntitlement` and the app cannot hold a token. That is what
    /// kept the UI tours out of CI, which cannot sign.
    public init(service: String, accessGroup: String? = nil, inMemory: Bool = false) {
        self.service = service
        self.accessGroup = accessGroup
        self.isInMemory = inMemory
    }

    /// Process-lifetime storage, keyed the same way the keychain is.
    private static let memory = MemoryStore()

    private final class MemoryStore: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: String] = [:]

        func get(_ key: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            return values[key]
        }
        func set(_ value: String, for key: String) {
            lock.lock()
            defer { lock.unlock() }
            values[key] = value
        }
        func keys() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return Array(values.keys)
        }
        func remove(_ key: String) {
            lock.lock()
            defer { lock.unlock() }
            values[key] = nil
        }
    }

    private func memoryKey(_ account: String) -> String { "\(service)\u{1}\(account)" }

    /// `$(AppIdentifierPrefix)` is expanded in the entitlement but not in a
    /// Swift literal, so the team prefix is read back from the app's own
    /// keychain item at runtime.
    private static func qualified(_ group: String) -> String {
        if group.contains("."), group.first?.isNumber == true { return group }
        guard let prefix = teamPrefix else { return group }
        return prefix + group
    }

    private static let teamPrefix: String? = {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: "social.aloha.app.prefix-probe",
            kSecAttrService as String: "social.aloha.app.prefix-probe",
            kSecReturnAttributes as String: true,
        ]
        #if os(macOS)
            // The file-based keychain records no access group, so the probe
            // has to land where the shared items do.
            query[kSecUseDataProtectionKeychain as String] = true
        #endif
        var item: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            var add = query
            add.removeValue(forKey: kSecReturnAttributes as String)
            add[kSecValueData as String] = Data()
            SecItemAdd(add as CFDictionary, nil)
            status = SecItemCopyMatching(query as CFDictionary, &item)
        }
        guard status == errSecSuccess,
            let attributes = item as? [String: Any],
            let group = attributes[kSecAttrAccessGroup as String] as? String,
            let dot = group.firstIndex(of: ".")
        else { return nil }
        return String(group[...dot])
    }()

    public enum KeychainError: Error, Sendable {
        case unexpectedStatus(OSStatus)
        case malformedData
    }

    /// `errSecMissingEntitlement`: the build's profile does not grant the
    /// access group. Happens on every unsigned build and on any App ID without
    /// Keychain Sharing — and it used to make sign-in fail silently.
    private static let missingEntitlement: OSStatus = -34018

    private func baseQuery(account: String, useGroup: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if useGroup, let accessGroup {
            query[kSecAttrAccessGroup as String] = Self.qualified(accessGroup)
            #if os(macOS)
                // A Mac keeps two keychains, and only the data protection one
                // honours an access group: in the file-based keychain the
                // group is ignored and the widget extension could never read
                // what the app wrote. The fallback below (`useGroup: false`)
                // is the file-based keychain, which is what an unsigned build
                // still gets.
                query[kSecUseDataProtectionKeychain as String] = true
            #endif
        }
        return query
    }

    /// Runs `operation` with the access group, and again without it if the
    /// entitlement is missing. Sharing with extensions is lost in that case;
    /// the app itself keeps working, which is the right trade.
    private func withGroupFallback<T>(
        _ operation: (_ useGroup: Bool) throws -> T
    ) throws -> T {
        do {
            return try operation(accessGroup != nil)
        } catch KeychainError.unexpectedStatus(let status)
            where status == Self.missingEntitlement && accessGroup != nil
        {
            return try operation(false)
        }
    }

    public func set(_ value: String, for account: String) throws {
        if isInMemory {
            Self.memory.set(value, for: memoryKey(account))
            return
        }
        try withGroupFallback { useGroup in
            try write(value, account: account, useGroup: useGroup)
        }
    }

    public func get(_ account: String) throws -> String? {
        if isInMemory { return Self.memory.get(memoryKey(account)) }
        // The closure's result type was inferred from a single-expression body
        // before the in-memory branch was added; it needs saying now.
        return try withGroupFallback { useGroup -> String? in
            if let value = try read(account: account, useGroup: useGroup) { return value }
            #if os(macOS)
                // Written before the Mac shared its keychain group, an item
                // sits in the file-based keychain. It is carried over on the
                // first read, so a sign-in made with an older build survives
                // this one instead of asking again.
                if useGroup, let legacy = try? read(account: account, useGroup: false) {
                    try? write(legacy, account: account, useGroup: true)
                    SecItemDelete(baseQuery(account: account, useGroup: false) as CFDictionary)
                    return legacy
                }
            #endif
            return nil
        }
    }

    public func remove(_ account: String) throws {
        if isInMemory {
            Self.memory.remove(memoryKey(account))
            return
        }
        try withGroupFallback { useGroup in
            let status = SecItemDelete(
                baseQuery(account: account, useGroup: useGroup) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError.unexpectedStatus(status)
            }
            #if os(macOS)
                // A copy left in the file-based keychain would be carried
                // back by the next read: signing out has to remove both.
                if useGroup {
                    SecItemDelete(baseQuery(account: account, useGroup: false) as CFDictionary)
                }
            #endif
        }
    }

    /// The name of every item of this service, which no secret is read for.
    ///
    /// On a Mac only from the access group: the file-based keychain an
    /// unsigned build falls back to is one for the whole user, and what is in
    /// it may be another build's.
    public func accountNames() throws -> [String] {
        if isInMemory {
            let prefix = memoryKey("")
            return Self.memory.keys().filter { $0.hasPrefix(prefix) }
                .map { String($0.dropFirst(prefix.count)) }
        }
        #if os(macOS)
            guard accessGroup != nil else { return [] }
        #endif
        var query = baseQuery(account: "", useGroup: accessGroup != nil)
        query[kSecAttrAccount as String] = nil
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        var items: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let found = items as? [[String: Any]] else { throw KeychainError.malformedData }
        return found.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    private func write(_ value: String, account: String, useGroup: Bool) throws {
        var query = baseQuery(account: account, useGroup: useGroup)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(updateStatus)
        }

        query.merge(attributes) { _, new in new }
        let addStatus = SecItemAdd(query as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError.unexpectedStatus(addStatus)
        }
    }

    private func read(account: String, useGroup: Bool) throws -> String? {
        var query = baseQuery(account: account, useGroup: useGroup)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.malformedData
        }
        return value
    }
}

/// The OAuth client registration for one instance host.
///
/// Cached per host and reused for every subsequent account on that host — which
/// is only safe because Nextcloud Social moved authorisations to a table of
/// their own, so one app row holds many tokens.
public struct ClientRegistration: Codable, Sendable, Hashable {
    public var host: String
    public var clientID: String
    public var clientSecret: String
    public var redirectURI: String
    public var registeredAt: Date

    public init(
        host: String, clientID: String, clientSecret: String,
        redirectURI: String = OAuthService.redirectURI, registeredAt: Date = Date()
    ) {
        self.host = host
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.redirectURI = redirectURI
        self.registeredAt = registeredAt
    }
}

/// Reads and writes both kinds of secret, and is the only thing that does.
public struct CredentialStore: Sendable {
    private let tokens: KeychainStore
    private let clients: KeychainStore

    /// `namespace` sets a store apart from the others in this process, whose
    /// in-memory items are shared: for a test that lists or purges them.
    public init(accessGroup: String? = nil, inMemory: Bool = false, namespace: String = "") {
        tokens = KeychainStore(
            service: KeychainStore.tokenService + namespace, accessGroup: accessGroup,
            inMemory: inMemory)
        clients = KeychainStore(
            service: KeychainStore.clientService + namespace, accessGroup: accessGroup,
            inMemory: inMemory)
    }

    private static let pushPrefix = "push-"
    private static let nextcloudPrefix = "nextcloud-"

    /// Every account a secret is kept for.
    public func accountIDs() throws -> Set<UUID> {
        Set(
            try tokens.accountNames().compactMap { name in
                for prefix in [Self.pushPrefix, Self.nextcloudPrefix]
                where name.hasPrefix(prefix) {
                    return UUID(uuidString: String(name.dropFirst(prefix.count)))
                }
                return UUID(uuidString: name)
            })
    }

    /// Every secret of one account. Each is tried whatever became of the
    /// others.
    public func removeSecrets(for accountID: UUID) {
        try? removeToken(for: accountID)
        try? removeNextcloudCredentials(for: accountID)
        try? removePushKeys(for: accountID)
    }

    /// Keyed by the account's client-generated UUID, never by the handle — a
    /// handle can change, and a key that moves loses the token behind it.
    public func token(for accountID: UUID) throws -> String? {
        try tokens.get(accountID.uuidString)
    }

    public func setToken(_ token: String, for accountID: UUID) throws {
        try tokens.set(token, for: accountID.uuidString)
    }

    public func removeToken(for accountID: UUID) throws {
        try tokens.remove(accountID.uuidString)
    }

    public func registration(forHost host: String) throws -> ClientRegistration? {
        guard let raw = try clients.get(host.lowercased()),
            let data = raw.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(ClientRegistration.self, from: data)
    }

    public func setRegistration(_ registration: ClientRegistration) throws {
        let data = try JSONEncoder().encode(registration)
        guard let raw = String(data: data, encoding: .utf8) else { return }
        try clients.set(raw, for: registration.host.lowercased())
    }

    public func removeRegistration(forHost host: String) throws {
        try clients.remove(host.lowercased())
    }

    /// The Web Push key pair lives beside the token, under the same
    /// `ThisDeviceOnly` accessibility class — a push key that syncs is a push
    /// key another device can decrypt with.
    public func pushKeys(for accountID: UUID) throws -> String? {
        try tokens.get("\(Self.pushPrefix)\(accountID.uuidString)")
    }

    public func setPushKeys(_ keys: String, for accountID: UUID) throws {
        try tokens.set(keys, for: "\(Self.pushPrefix)\(accountID.uuidString)")
    }

    public func removePushKeys(for accountID: UUID) throws {
        try tokens.remove("\(Self.pushPrefix)\(accountID.uuidString)")
    }

    func nextcloudRaw(for accountID: UUID) throws -> String? {
        try tokens.get("\(Self.nextcloudPrefix)\(accountID.uuidString)")
    }

    func setNextcloudRaw(_ value: String, for accountID: UUID) throws {
        try tokens.set(value, for: "\(Self.nextcloudPrefix)\(accountID.uuidString)")
    }

    public func removeNextcloudCredentials(for accountID: UUID) throws {
        try tokens.remove("\(Self.nextcloudPrefix)\(accountID.uuidString)")
    }
}
