import Foundation
import Security

/// API keys, in the Keychain rather than in UserDefaults.
///
/// UserDefaults is a plist in the user's Library that every process running as
/// them can read, and it lands in backups and in sync. A key that bills the
/// user's card does not belong there. The Keychain costs about forty lines and
/// is the only reason this file exists.
enum Keychain {
    private static let service = "com.clockworkwellness.hermes-widget"

    /// Stored per provider kind, so switching from OpenAI to Anthropic and back
    /// does not mean pasting the first key again.
    static func key(for kind: String) -> String {
        var query = base(kind)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Empty deletes the entry rather than storing a blank one — "no key" and
    /// "a key that is the empty string" are the same thing to every caller, and
    /// only one of them leaves something behind in Keychain Access.
    @discardableResult
    static func setKey(_ value: String, for kind: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return delete(kind) }

        let data = Data(trimmed.utf8)
        // Try to update an existing item first: SecItemAdd on a duplicate fails
        // with errSecDuplicateItem rather than overwriting.
        let updated = SecItemUpdate(base(kind) as CFDictionary,
                                    [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return true }

        var add = base(kind)
        add[kSecValueData as String] = data
        // The key is only needed while the app is running and the user is
        // logged in, and it should not travel to their other Macs — a key
        // synced to a machine the user did not set up is a surprise.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func delete(_ kind: String) -> Bool {
        let status = SecItemDelete(base(kind) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private static func base(_ kind: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "provider.\(kind)",
        ]
    }
}
