import Foundation
import Security

protocol CloudSessionStore {
    func load() -> CloudAuthSession?
    func save(_ session: CloudAuthSession) throws
    func clear()
}

struct CloudCredentialStore: CloudSessionStore {
    private static let service = "it.letscode.touge-dash.cloud"
    private static let account = "current-session"

    func load() -> CloudAuthSession? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder.tougeDashCloud().decode(CloudAuthSession.self, from: data)
    }

    func save(_ session: CloudAuthSession) throws {
        let data = try JSONEncoder.tougeDashCloud().encode(session)
        let key: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var insertion = key
            attributes.forEach { insertion[$0.key] = $0.value }
            guard SecItemAdd(insertion as CFDictionary, nil) == errSecSuccess else {
                throw CloudAPIError.invalidResponse
            }
        } else if status != errSecSuccess {
            throw CloudAPIError.invalidResponse
        }
    }

    func clear() {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ] as CFDictionary)
    }
}
