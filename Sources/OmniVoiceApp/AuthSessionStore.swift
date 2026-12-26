import Foundation
import LocalAuthentication
import Security

/// The signed-in user's WorkOS session. Only the user's own tokens live here — the
/// WorkOS API secret stays server-side in the Worker.
struct AuthSession: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String
    var userId: String
    var email: String
    /// Access-token expiry (epoch seconds), used to decide when to refresh.
    var expiresAt: Date
}

/// Persists the ``AuthSession`` in the macOS Keychain as a JSON blob. Mirrors
/// `HuggingFaceTokenStore`: update-then-add, device-only after first unlock.
struct AuthSessionStore: Sendable {
    private let service = "com.omnicadence.auth"
    private let legacyService = "com.omnispeak.auth"
    private let account = "session"

    func load(allowUI: Bool = false) -> AuthSession? {
        load(service: service, allowUI: allowUI) ?? load(service: legacyService, allowUI: allowUI)
    }

    private func load(service targetService: String, allowUI: Bool) -> AuthSession? {
        var query = baseQuery(service: targetService)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowUI {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(AuthSession.self, from: data)
    }

    func save(_ session: AuthSession) throws {
        let data = try JSONEncoder().encode(session)

        let attributes = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery(service: service) as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            return
        }
        if status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            _ = SecItemDelete(baseQuery(service: service) as CFDictionary)
            status = errSecItemNotFound
        }

        if status == errSecItemNotFound {
            var item = baseQuery(service: service)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.status(addStatus)
            }
            return
        }

        throw KeychainError.status(status)
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery(service: service) as CFDictionary)
        let legacyStatus = SecItemDelete(baseQuery(service: legacyService) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
        guard legacyStatus == errSecSuccess || legacyStatus == errSecItemNotFound else {
            throw KeychainError.status(legacyStatus)
        }
    }

    private func baseQuery(service targetService: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: targetService,
            kSecAttrAccount as String: account,
        ]
    }
}
