import Foundation
import LocalAuthentication
import Security

/// Stores LLM provider secrets (API keys, OAuth access/refresh tokens) in the Keychain —
/// one generic-password item per (provider, field) — so they never sit in the plaintext
/// preferences plist. Mirrors `HuggingFaceTokenStore`.
struct LLMSecretStore: Sendable {
    enum Field: String, Sendable {
        case apiKey
        case oauthAccessToken
        case oauthRefreshToken
    }

    private let service = "com.omnicadence.llm-secrets"
    private let legacyService = "com.omnispeak.llm-secrets"

    func value(provider: String, field: Field, allowUI: Bool = true) -> String? {
        load(account: account(provider, field), service: service, allowUI: allowUI)
            ?? load(account: account(provider, field), service: legacyService, allowUI: allowUI)
    }

    /// Stores the secret, or removes it when `value` is empty. Returns true on success.
    @discardableResult
    func setValue(_ value: String, provider: String, field: Field) -> Bool {
        save(value, account: account(provider, field))
    }

    private func account(_ provider: String, _ field: Field) -> String {
        "\(provider).\(field.rawValue)"
    }

    private func load(account: String, service targetService: String, allowUI: Bool) -> String? {
        var query = baseQuery(account, service: targetService)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowUI {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let secret = String(data: data, encoding: .utf8),
              !secret.isEmpty else {
            return nil
        }
        return secret
    }

    @discardableResult
    private func save(_ value: String, account: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return delete(account: account)
        }

        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery(account, service: service) as CFDictionary, update as CFDictionary)
        if status == errSecSuccess {
            return true
        }
        if status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            _ = SecItemDelete(baseQuery(account, service: service) as CFDictionary)
            status = errSecItemNotFound
        }
        if status == errSecItemNotFound {
            var item = baseQuery(account, service: service)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    private func delete(account: String) -> Bool {
        let status = SecItemDelete(baseQuery(account, service: service) as CFDictionary)
        let legacyStatus = SecItemDelete(baseQuery(account, service: legacyService) as CFDictionary)
        let okPrimary = status == errSecSuccess || status == errSecItemNotFound
        let okLegacy = legacyStatus == errSecSuccess || legacyStatus == errSecItemNotFound
        return okPrimary && okLegacy
    }

    private func baseQuery(_ account: String, service targetService: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: targetService,
            kSecAttrAccount as String: account,
        ]
    }
}
