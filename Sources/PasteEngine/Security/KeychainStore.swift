import Foundation
import LocalAuthentication
import Security

/// Stores one small secret blob as a generic-password Keychain item.
///
/// Placement strategy:
/// 1. The **data-protection keychain** (`kSecUseDataProtectionKeychain`) is tried first. It honours
///    `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and never shows UI for our items.
/// 2. When the binary lacks the keychain entitlement (`errSecMissingEntitlement`, −34018 — e.g. a
///    developer-signed build without a provisioning profile) it falls back to the **login
///    keychain**, whose per-item ACL trusts only the code signature that created the item.
///
/// Reads and deletes always look at both places. Item contents are never logged.
struct KeychainStore: Sendable {
    let service: String
    let account: String
    let label: String

    init(service: String, account: String, label: String = "Paste Engine Vault Key") {
        self.service = service
        self.account = account
        self.label = label
    }

    enum Location: String, Sendable {
        case dataProtection
        case login
    }

    // MARK: Read

    /// Returns the stored data, or `nil` when no item exists in either keychain.
    /// - Parameter allowUI: when `false`, data-protection keychain reads fail instead of prompting.
    ///   (Login-keychain ACL confirmations can't be suppressed by the API; they only appear when the
    ///   app's code signature changed since the item was written.)
    func read(allowUI: Bool = false) throws -> Data? {
        switch copyData(location: .dataProtection, allowUI: allowUI) {
        case .found(let data): return data
        case .failed(let status) where status != errSecMissingEntitlement: throw VaultError.keychain(status)
        default: break
        }
        switch copyData(location: .login, allowUI: allowUI) {
        case .found(let data): return data
        case .notFound: return nil
        case .failed(let status): throw VaultError.keychain(status)
        }
    }

    // MARK: Write

    /// Creates or replaces the item. Returns where it was stored.
    @discardableResult
    func write(_ data: Data) throws -> Location {
        let status = upsert(data, location: .dataProtection)
        if status == errSecSuccess {
            // A stale copy in the login keychain (from an earlier build without the entitlement)
            // must not outlive the authoritative item: remove it.
            _ = deleteItem(location: .login)
            return .dataProtection
        }
        guard status == errSecMissingEntitlement else { throw VaultError.keychain(status) }
        let legacyStatus = upsert(data, location: .login)
        guard legacyStatus == errSecSuccess else { throw VaultError.keychain(legacyStatus) }
        return .login
    }

    // MARK: Delete

    /// Deletes the item from both keychains. A missing item is not an error.
    ///
    /// Crypto-shred depends on this, so it does not trust a single `SecItemDelete`: the legacy
    /// (login) keychain can match several items (duplicates, or copies in other keychains on the
    /// search list) and older macOS releases delete only the first match. Each location is
    /// deleted repeatedly until nothing matches any more.
    func delete() throws {
        for location in [Location.dataProtection, .login] {
            var attempts = 0
            deleting: while true {
                let status = deleteItem(location: location)
                switch status {
                case errSecItemNotFound, errSecMissingEntitlement:
                    break deleting
                case errSecSuccess:
                    attempts += 1
                    // Something keeps re-creating matches: report instead of spinning forever.
                    guard attempts < Self.maximumDeleteAttempts else { throw VaultError.keychain(errSecDuplicateItem) }
                default:
                    throw VaultError.keychain(status)
                }
            }
        }
    }

    static let maximumDeleteAttempts = 32

    // MARK: - Private

    private enum CopyResult {
        case found(Data)
        case notFound
        case failed(OSStatus)
    }

    private func baseQuery(location: Location) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        switch location {
        case .dataProtection:
            query[kSecUseDataProtectionKeychain as String] = true
            // Never synced to iCloud Keychain: the key is bound to this Mac.
            query[kSecAttrSynchronizable as String] = false
        case .login:
            // Legacy keychain items are never synchronizable; leaving the attribute out keeps the
            // query on the login keychain.
            query[kSecUseDataProtectionKeychain as String] = false
        }
        return query
    }

    private func copyData(location: Location, allowUI: Bool) -> CopyResult {
        var query = baseQuery(location: location)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowUI {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return .failed(errSecDecode) }
            return .found(data)
        case errSecItemNotFound:
            return .notFound
        default:
            return .failed(status)
        }
    }

    private func upsert(_ data: Data, location: Location) -> OSStatus {
        let query = baseQuery(location: location)
        var attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: label,
        ]
        if location == .dataProtection {
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        guard updateStatus == errSecItemNotFound else { return updateStatus }

        var addQuery = query
        addQuery.merge(attributes) { _, new in new }
        addQuery[kSecAttrDescription as String] = "Encryption key for the Paste Engine vault"
        return SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func deleteItem(location: Location) -> OSStatus {
        SecItemDelete(baseQuery(location: location) as CFDictionary)
    }
}
