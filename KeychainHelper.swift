import Foundation
import Security

public enum KeychainError: LocalizedError, Equatable {
    case invalidData
    case statusError(OSStatus)
    case itemNotFound
    case duplicateItem

    public var errorDescription: String? {
        switch self {
        case .invalidData:
            return "Failed to encode key data."
        case .statusError(let status):
            if let msg = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(msg)"
            }
            return "Keychain error code: \(status)"
        case .itemNotFound:
            return "Item not found in Keychain."
        case .duplicateItem:
            return "Item already exists in Keychain."
        }
    }
}

public struct ConflictCandidate: Identifiable, Equatable {
    public let id: String
    public let key: String

    public init(id: String, key: String) {
        self.id = id
        self.key = key
    }

    public var maskedKey: String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 8 else {
            return "••••••••"
        }
        return "\(trimmed.prefix(4))...\(trimmed.suffix(4))"
    }
}

/// Identifies one Keychain item without its secret.
public struct KeychainEntry: Equatable {
    public let service: String
    public let account: String
}

/// The only place the app talks to the Keychain. `KeychainHelper` takes one, so tests inject an
/// in-memory store and never reach the login Keychain.
public protocol KeychainStore: AnyObject {
    /// `data` is set only when the query asks for it (kSecReturnData).
    func copyMatching(_ query: [String: Any]) -> (status: OSStatus, data: Data?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

#if GLOSSA_NO_SYSTEM_KEYCHAIN
/// Test builds compile without the Security item functions, so no test binary can reach the login
/// Keychain even if a test forgets to inject a store. Every call reports "not available".
public final class SystemKeychainStore: KeychainStore {
    public init() {}
    public func copyMatching(_ query: [String: Any]) -> (status: OSStatus, data: Data?) { (errSecNotAvailable, nil) }
    public func add(_ attributes: [String: Any]) -> OSStatus { errSecNotAvailable }
    public func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus { errSecNotAvailable }
    public func delete(_ query: [String: Any]) -> OSStatus { errSecNotAvailable }
}
#else
public final class SystemKeychainStore: KeychainStore {
    public init() {}
    public func copyMatching(_ query: [String: Any]) -> (status: OSStatus, data: Data?) {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }
    public func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    public func update(_ query: [String: Any], _ attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    public func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}
#endif

/// KeychainHelper provides secure storage and retrieval of AI API keys
/// using the macOS Security.framework (kSecClassGenericPassword).
public final class KeychainHelper {
    public static let shared = KeychainHelper()

    let store: KeychainStore
    let defaults: UserDefaults

    public static let defaultService = "com.glossa.macos.apikey"
    public static let legacyService = "com.lingobar.macos.apikey"
    public static let defaultAccount = "GROQ_API_KEY"
    public static let fallbackAccount = "GROQ_API_KEY_FALLBACK"
    public static let fallbackAccountPrefix = "com.glossa.macos.fallback."
    public static let maxFallbackSlots = 10
    public static let pendingRedundantCleanupKey = "com.glossa.macos.hasPendingRedundantCleanup"
    public static let legacyPendingRedundantCleanupKey = "com.lingobar.macos.hasPendingRedundantCleanup"

    public static func fallbackAccountName(index: Int) -> String {
        if index == 0 {
            return fallbackAccount
        }
        return "\(fallbackAccountPrefix)\(index)"
    }

    public static func getAllFallbackAccounts() -> [String] {
        var accounts = [fallbackAccount]
        for i in 1..<maxFallbackSlots {
            accounts.append(fallbackAccountName(index: i))
        }
        return accounts
    }

    /// Requested class for stored keys; items are never marked synchronizable.
    /// macOS ignores this attribute in the file-based login keychain that ad-hoc signed builds
    /// use. It takes effect only with the data-protection keychain, which needs a Developer ID
    /// signature and entitlement.
    public static var itemAccessibility: CFString { kSecAttrAccessibleWhenUnlockedThisDeviceOnly }

    // Explicit deletion flag to respect intentional user key removal
    static let explicitDeletionFlagKey = "com.glossa.macos.hasExplicitlyDeletedKey"
    static let legacyExplicitDeletionFlagKey = "com.lingobar.macos.hasExplicitlyDeletedKey"

    public private(set) var fallbackRecoveryWarning: String? = nil

    public init(service: String = defaultService, store: KeychainStore = SystemKeychainStore(), defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        recoverFallbackKeysAndCleanup(service: service)
    }

    /// Safely recovers residual unencrypted UserDefaults keys into Keychain when absence is confirmed.
    /// If conflicts are detected, stores them in indexed Keychain fallback accounts and purges UserDefaults.
    /// No secrets remain in plaintext UserDefaults.
    public func recoverFallbackKeys(service: String = defaultService) throws {
        let fallbackKeys = ["com.glossa.macos.fallback_api_key", "com.lingobar.macos.fallback_api_key", "GROQ_API_KEY"]

        // 1. If user explicitly deleted their key, purge residual fallback keys immediately without recovery
        if defaults.bool(forKey: Self.explicitDeletionFlagKey) || defaults.bool(forKey: Self.legacyExplicitDeletionFlagKey) {
            for key in fallbackKeys {
                defaults.removeObject(forKey: key)
            }
            var deletionFailedStatus: OSStatus? = nil
            for acc in Self.getAllFallbackAccounts() {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: acc
                ]
                let status = removeItem(query)
                if status != errSecSuccess && status != errSecItemNotFound {
                    deletionFailedStatus = status
                }
            }
            if let status = deletionFailedStatus {
                fallbackRecoveryWarning = "Keychain deletion error (\(status)). Cleanup will retry."
                return
            }
            fallbackRecoveryWarning = nil
            return
        }

        // Explicit Keychain read: do not mistake transient/locked Keychain errors for absence!
        var existingPrimary = try getKey(account: Self.defaultAccount, service: service)
        if existingPrimary?.isEmpty == true {
            existingPrimary = nil
        }

        var securedFallbacks: [(account: String, key: String)] = []
        for acc in Self.getAllFallbackAccounts() {
            if let val = try getKey(account: acc, service: service), !val.isEmpty {
                securedFallbacks.append((account: acc, key: val))
            }
        }

        for key in fallbackKeys {
            guard let raw = defaults.string(forKey: key),
                  let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines) as String?,
                  !candidate.isEmpty else {
                // Absent or empty value; cleanly purge key
                defaults.removeObject(forKey: key)
                continue
            }

            // If no primary key exists in Keychain, recover candidate into defaultAccount
            if existingPrimary == nil {
                do {
                    try saveKey(candidate, account: Self.defaultAccount, service: service)
                    defaults.removeObject(forKey: key)
                    existingPrimary = candidate
                    continue
                } catch {
                    fallbackRecoveryWarning = "Failed to store recovered key in Keychain: \(error.localizedDescription)"
                    throw error
                }
            }

            // Primary key exists. Check candidate against primary and already-secured fallback accounts:
            if candidate == existingPrimary || securedFallbacks.contains(where: { $0.key == candidate }) {
                defaults.removeObject(forKey: key)
                continue
            }

            // New distinct key: save into next available Keychain fallback account
            guard let nextAccount = Self.getAllFallbackAccounts().first(where: { acc in
                !securedFallbacks.contains(where: { $0.account == acc })
            }) else {
                // All fallback slots full, leave candidate in UserDefaults and surface warning
                fallbackRecoveryWarning = "Multiple conflicting keys found in local storage. Review in Settings."
                continue
            }

            do {
                try saveKey(candidate, account: nextAccount, service: service)
                defaults.removeObject(forKey: key)
                securedFallbacks.append((account: nextAccount, key: candidate))
            } catch {
                fallbackRecoveryWarning = "Failed to secure conflicting key in Keychain: \(error.localizedDescription)"
                throw error
            }
        }

        // Update warning based on secured fallbacks that differ from primary key
        let distinctConflicts = securedFallbacks.filter { $0.key != existingPrimary }
        if distinctConflicts.count > 1 {
            fallbackRecoveryWarning = "Multiple conflicting keys found in local storage. Review in Settings."
        } else if distinctConflicts.count == 1 {
            fallbackRecoveryWarning = "A conflicting key was found in local storage. Review in Settings."
        } else {
            fallbackRecoveryWarning = nil
        }
    }

    func recoverFallbackKeysAndCleanup(service: String = defaultService) {
        cleanupRedundantFallbacksIfNeeded(service: service)
        do {
            try recoverFallbackKeys(service: service)
        } catch {
            fallbackRecoveryWarning = "Storage recovery error: \(error.localizedDescription)"
            NSLog("KeychainHelper fallback recovery failed with error: %@", error.localizedDescription)
        }
    }

    /// Cleans up any redundant fallback Keychain items whose keys match the primary key.
    /// Retries if hasPendingRedundantCleanup was previously recorded.
    public func cleanupRedundantFallbacksIfNeeded(service: String = defaultService) {
        guard defaults.bool(forKey: Self.pendingRedundantCleanupKey) else {
            return
        }
        guard let primary = try? getKey(account: Self.defaultAccount, service: service), !primary.isEmpty else {
            return
        }

        var allCleaned = true
        for acc in Self.getAllFallbackAccounts() {
            if let val = try? getKey(account: acc, service: service), val == primary {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: acc
                ]
                let status = removeItem(query)
                if status != errSecSuccess && status != errSecItemNotFound {
                    allCleaned = false
                }
            }
        }
        if allCleaned {
            defaults.removeObject(forKey: Self.pendingRedundantCleanupKey)
        }
    }

    /// Returns all distinct pending conflict candidates stored in Keychain or UserDefaults.
    public func getPendingConflictCandidates(account: String = defaultAccount, service: String = defaultService) throws -> [ConflictCandidate] {
        cleanupRedundantFallbacksIfNeeded(service: service)
        if defaults.bool(forKey: Self.explicitDeletionFlagKey) || defaults.bool(forKey: Self.legacyExplicitDeletionFlagKey) {
            return []
        }
        let primaryKey = try getKey(account: account, service: service)
        guard let primary = primaryKey, !primary.isEmpty else {
            return []
        }

        var candidates: [ConflictCandidate] = []
        var seenKeys = Set<String>()
        seenKeys.insert(primary)

        // 1. Check all Keychain fallback accounts
        for acc in Self.getAllFallbackAccounts() {
            if let val = try getKey(account: acc, service: service), !val.isEmpty {
                if !seenKeys.contains(val) {
                    seenKeys.insert(val)
                    candidates.append(ConflictCandidate(id: acc, key: val))
                }
            }
        }

        // 2. Also check UserDefaults if any residual unmigrated keys exist
        let fallbackKeys = ["com.glossa.macos.fallback_api_key", "com.lingobar.macos.fallback_api_key", "GROQ_API_KEY"]
        for key in fallbackKeys {
            if let val = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines), !val.isEmpty {
                if !seenKeys.contains(val) {
                    seenKeys.insert(val)
                    candidates.append(ConflictCandidate(id: key, key: val))
                }
            }
        }

        return candidates
    }

    public var pendingConflictCandidates: [ConflictCandidate] {
        do {
            return try getPendingConflictCandidates()
        } catch {
            return []
        }
    }

    /// Returns the first conflicting fallback key if one exists, for backward compatibility.
    public func getPendingFallbackConflictKey(account: String = defaultAccount, service: String = defaultService) throws -> String? {
        let candidates = try getPendingConflictCandidates(account: account, service: service)
        return candidates.first?.key
    }

    public var pendingFallbackConflictKey: String? {
        return pendingConflictCandidates.first?.key
    }

    /// Resolves the pending fallback conflict by either adopting it as the primary key or discarding it.
    public func resolveFallbackConflict(useFallbackKey: Bool, account: String = defaultAccount, service: String = defaultService) throws {
        if useFallbackKey {
            if let candidates = try? getPendingConflictCandidates(account: account, service: service), let first = candidates.first {
                try saveKey(first.key, account: account, service: service)
                do {
                    try discardConflictCandidate(id: first.id, service: service)
                    defaults.removeObject(forKey: Self.pendingRedundantCleanupKey)
                } catch {
                    defaults.set(true, forKey: Self.pendingRedundantCleanupKey)
                    throw error
                }
                return
            }
        }
        try discardFallbackConflict(service: service)
    }

    /// Discards a single conflict candidate by ID (Keychain account name or UserDefaults key).
    public func discardConflictCandidate(id: String, service: String = defaultService) throws {
        let fallbackKeys = ["com.glossa.macos.fallback_api_key", "com.lingobar.macos.fallback_api_key", "GROQ_API_KEY"]
        if fallbackKeys.contains(id) {
            defaults.removeObject(forKey: id)
        } else {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: id
            ]
            let status = removeItem(query)
            if status != errSecSuccess && status != errSecItemNotFound {
                throw KeychainError.statusError(status)
            }
        }

        // Immediate in-session migration retry: freeing a slot allows pending UserDefaults candidates to be secured
        try? recoverFallbackKeys(service: service)

        // Recompute warning based on remaining candidates
        if let remaining = try? getPendingConflictCandidates(service: service) {
            if remaining.count > 1 {
                fallbackRecoveryWarning = "Multiple conflicting keys found in local storage. Review in Settings."
            } else if remaining.count == 1 {
                fallbackRecoveryWarning = "A conflicting key was found in local storage. Review in Settings."
            } else {
                fallbackRecoveryWarning = nil
            }
        } else {
            fallbackRecoveryWarning = nil
        }
    }

    /// Purges all residual fallback storage from UserDefaults and all fallback Keychain accounts.
    public func discardFallbackConflict(service: String = defaultService) throws {
        let fallbackKeys = ["com.glossa.macos.fallback_api_key", "com.lingobar.macos.fallback_api_key", "GROQ_API_KEY"]
        for key in fallbackKeys {
            defaults.removeObject(forKey: key)
        }
        for acc in Self.getAllFallbackAccounts() {
            let fallbackQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: acc
            ]
            let status = removeItem(fallbackQuery)
            if status != errSecSuccess && status != errSecItemNotFound {
                throw KeychainError.statusError(status)
            }
        }
        fallbackRecoveryWarning = nil
    }

    /// Deletes an item. macOS refuses (-25244, errSecInvalidOwnerEdit) when the item was created by
    /// an earlier build of this ad-hoc signed app, but still allows overwriting it, so the secret is
    /// replaced with a blank. `getKey` trims, so a blank reads as absent. (Empty data is ignored by
    /// the Keychain, hence one space.)
    func removeItem(_ query: [String: Any]) -> OSStatus {
        let status = store.delete(query)
        guard status == errSecInvalidOwnerEdit else { return status }
        let blank: [String: Any] = [kSecValueData as String: Data(" ".utf8)]
        return store.update(query, blank)
    }

    /// Saves or updates the API key in the macOS Keychain under the specified account and service.
    /// Throws KeychainError on failure. Never stores keys in unencrypted plaintext.
    public func saveKey(_ key: String, account: String = defaultAccount, service: String = defaultService) throws {
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmedKey.data(using: .utf8) else {
            throw KeychainError.invalidData
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        // Check if item already exists
        let checkStatus = store.copyMatching(query).status
        if checkStatus == errSecSuccess {
            // Item exists: update with SecItemUpdate
            let updateAttributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: Self.itemAccessibility
            ]
            let updateStatus = store.update(query, updateAttributes)
            guard updateStatus == errSecSuccess else {
                throw KeychainError.statusError(updateStatus)
            }
        } else if checkStatus == errSecItemNotFound {
            // Item does not exist: add new item
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = Self.itemAccessibility
            attributes[kSecAttrSynchronizable as String] = false

            let addStatus = store.add(attributes)
            if addStatus == errSecDuplicateItem {
                // In case of concurrent write, fallback to SecItemUpdate
                let updateAttributes: [String: Any] = [
                    kSecValueData as String: data,
                    kSecAttrAccessible as String: Self.itemAccessibility
                ]
                let updateStatus = store.update(query, updateAttributes)
                guard updateStatus == errSecSuccess else {
                    throw KeychainError.statusError(updateStatus)
                }
            } else if addStatus != errSecSuccess {
                throw KeychainError.statusError(addStatus)
            }
        } else {
            throw KeychainError.statusError(checkStatus)
        }

        // When saving a primary key:
        // Only purge secondary/fallback accounts if cleanup was pending from a prior user deletion.
        // Otherwise leave them intact so an unresolved conflict is not destroyed.
        // Both flags are cleared: `getKey` honours either, including the pre-rename LingoBar one.
        if account == Self.defaultAccount {
            if defaults.bool(forKey: Self.explicitDeletionFlagKey) || defaults.bool(forKey: Self.legacyExplicitDeletionFlagKey) {
                for acc in Self.getAllFallbackAccounts() {
                    let fallbackQuery: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: service,
                        kSecAttrAccount as String: acc
                    ]
                    let fallbackStatus = removeItem(fallbackQuery)
                    if fallbackStatus != errSecSuccess && fallbackStatus != errSecItemNotFound {
                        throw KeychainError.statusError(fallbackStatus)
                    }
                }
            }
            defaults.removeObject(forKey: Self.explicitDeletionFlagKey)
            defaults.removeObject(forKey: Self.legacyExplicitDeletionFlagKey)
        }
    }

    /// Retrieves the stored API key from the macOS Keychain.
    /// Returns nil if item does not exist or was explicitly deleted, or throws KeychainError on system failure.
    public func getKey(account: String = defaultAccount, service: String = defaultService) throws -> String? {
        if account == Self.defaultAccount && (defaults.bool(forKey: Self.explicitDeletionFlagKey) || defaults.bool(forKey: Self.legacyExplicitDeletionFlagKey)) {
            return nil
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        let (status, itemData) = store.copyMatching(query)
        if status == errSecSuccess, let data = itemData, let key = String(data: data, encoding: .utf8) {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        } else if status != errSecSuccess && status != errSecItemNotFound {
            throw KeychainError.statusError(status)
        }

        // Dual-service fallback read: Check legacy service (com.lingobar.macos.apikey) and auto-migrate
        if service == Self.defaultService {
            let legacyQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: Self.legacyService,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            let (legacyStatus, legacyItem) = store.copyMatching(legacyQuery)
            if legacyStatus == errSecSuccess, let legacyData = legacyItem, let legacyKeyStr = String(data: legacyData, encoding: .utf8) {
                let trimmedLegacy = legacyKeyStr.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedLegacy.isEmpty {
                    // Silently auto-migrate legacy key into the new Glossa Keychain service
                    do {
                        try saveKey(trimmedLegacy, account: account, service: Self.defaultService)
                        NSLog("[Glossa] Auto-migrated API key for account '%@' from legacy LingoBar service", account)
                    } catch {
                        NSLog("[Glossa] Failed to auto-save migrated key: %@", error.localizedDescription)
                    }
                    return trimmedLegacy
                }
            }
        }

        return nil
    }

    /// Deletes the stored API key from the macOS Keychain.
    /// Persists deletion intent and purges plaintext fallbacks first to ensure safety against partial Keychain deletion failure.
    /// Every copy is attempted, including legacy-service ones (a survivor would be migrated back), and
    /// the first failure is thrown afterwards. Returns the entries that remain as blanks.
    @discardableResult
    public func deleteKey(account: String = defaultAccount, service: String = defaultService) throws -> [KeychainEntry] {
        // 1. Immediately record deletion intent and purge plaintext fallback keys if default Groq account
        // Persisted first so partial failure of Keychain calls can never resurrect an old key on restart.
        if account == Self.defaultAccount {
            defaults.set(true, forKey: Self.explicitDeletionFlagKey)
            defaults.set(true, forKey: Self.legacyExplicitDeletionFlagKey)
            defaults.removeObject(forKey: "com.glossa.macos.fallback_api_key")
            defaults.removeObject(forKey: "com.lingobar.macos.fallback_api_key")
            defaults.removeObject(forKey: "GROQ_API_KEY")
        }

        // 2. Primary account, then secondary fallback accounts, in the current and legacy services
        let accounts = account == Self.defaultAccount ? [account] + Self.getAllFallbackAccounts() : [account]
        let services = service == Self.defaultService ? [service, Self.legacyService] : [service]
        var emptied: [KeychainEntry] = []
        var firstFailure: OSStatus?
        for acc in accounts {
            for svc in services {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: svc,
                    kSecAttrAccount as String: acc
                ]
                let status = removeItem(query)
                if status == errSecSuccess {
                    // Still present after a successful removal means it could only be blanked
                    if store.copyMatching(query).status == errSecSuccess {
                        emptied.append(KeychainEntry(service: svc, account: acc))
                    }
                } else if status != errSecItemNotFound {
                    firstFailure = firstFailure ?? status
                }
            }
        }
        if let status = firstFailure {
            throw KeychainError.statusError(status)
        }
        return emptied
    }
}
