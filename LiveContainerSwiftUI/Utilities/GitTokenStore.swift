import Foundation
import Security

enum GitTokenStore {
    typealias Provider = GitReleaseImport.Provider

    enum StorageError: Error { case invalid, keychain }

    private static func query(for provider: Provider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: provider == .github ? "com.kdt.livecontainer.github-api" : "com.kdt.livecontainer.gitlab-api",
         kSecAttrAccount as String: provider == .github ? "fine-grained-token" : "read-api-token"]
    }

    static func normalized(_ value: String, provider: Provider = .github) -> String? {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix(provider.tokenPrefix), ((provider == .github ? 24 : 14)...512).contains(token.utf8.count),
              token.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || (provider == .gitlab && $0 == 45)
              }) else { return nil }
        return token
    }

    static func read(provider: Provider = .github) -> String? {
        var item = query(for: provider)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8).flatMap { normalized($0, provider: provider) }
    }

    static func save(_ input: String, provider: Provider = .github) throws {
        guard let token = normalized(input, provider: provider) else { throw StorageError.invalid }
        let value = Data(token.utf8)
        let query = query(for: provider)
        var item = query
        item[kSecValueData as String] = value
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let changes = [kSecValueData as String: value]
            guard SecItemUpdate(query as CFDictionary, changes as CFDictionary) == errSecSuccess else {
                throw StorageError.keychain
            }
        } else if status != errSecSuccess {
            throw StorageError.keychain
        }
    }

    static func remove(provider: Provider = .github) throws {
        let status = SecItemDelete(query(for: provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StorageError.keychain }
    }
}
