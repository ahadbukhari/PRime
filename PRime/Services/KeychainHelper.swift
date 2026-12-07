import Foundation
import Security

nonisolated enum KeychainHelper {
    enum Lookup: Sendable {
        case found(String)
        case missing
        /// There may be a token, but macOS didn't hand it over.
        case failed(String)
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "PRime",
            kSecAttrAccount as String: "github-token"
        ]
    }

    @discardableResult
    static func saveToken(_ token: String) -> Bool {
        let value = [kSecValueData as String: Data(token.utf8)]
        // In place where possible, so there is never a moment with nothing saved.
        if SecItemUpdate(query as CFDictionary, value as CFDictionary) == errSecSuccess { return true }
        deleteToken()
        let add = query.merging(value) { $1 }
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func loadToken() -> Lookup {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return .missing }
        guard status == errSecSuccess else {
            return .failed(SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status).")
        }
        guard let data = item as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            return .missing
        }
        return .found(token)
    }

    static func deleteToken() {
        SecItemDelete(query as CFDictionary)
    }
}
