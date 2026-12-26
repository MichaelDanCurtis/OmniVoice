import Foundation
import LocalAuthentication
import Security

struct HuggingFaceTokenStore: Sendable {
    private let service = "com.omnicadence.huggingface"
    private let legacyService = "com.omnispeak.huggingface"
    private let account = "user-token"

    func load(allowUI: Bool = false) -> String? {
        load(service: service, allowUI: allowUI) ?? load(service: legacyService, allowUI: allowUI)
    }

    private func load(service targetService: String, allowUI: Bool) -> String? {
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
        guard status == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return token
    }

    func save(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            try delete()
            return
        }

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

enum KeychainError: LocalizedError {
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .status(let status):
            "Keychain returned status \(status)"
        }
    }
}
