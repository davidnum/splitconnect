import Foundation
import Security

enum SecretKind: String, CaseIterable {
    case password
    case tokenSecret = "token"
    case gatewaySecret = "gateway"

    var service: String { "io.github.davidnum.splitconnect.\(rawValue)" }

    var labelSuffix: String {
        switch self {
        case .password: String(localized: "password")
        case .tokenSecret: String(localized: "OTP secret")
        case .gatewaySecret: String(localized: "gateway address secret")
        }
    }
}

enum KeychainError: LocalizedError {
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .status(let code):
            let message = SecCopyErrorMessageString(code, nil) as String? ?? String(localized: "code \(code)")
            return String(localized: "Keychain: \(message)")
        }
    }
}

enum KeychainStore {
    static func read(_ kind: SecretKind, profileID: UUID) throws -> String? {
        var query = baseQuery(kind, profileID: profileID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.status(status)
        }
    }

    static func save(_ value: String?, kind: SecretKind, profileID: UUID, profileName: String) throws {
        guard let value, !value.isEmpty else {
            try delete(kind, profileID: profileID)
            return
        }
        let data = Data(value.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrLabel as String: "SplitConnect — \(profileName): \(kind.labelSuffix)",
        ]
        let status = SecItemUpdate(baseQuery(kind, profileID: profileID) as CFDictionary, attributes as CFDictionary)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var query = baseQuery(kind, profileID: profileID)
            query.merge(attributes) { $1 }
            query[kSecAttrDescription as String] = "SplitConnect VPN"
            let addStatus = SecItemAdd(query as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.status(addStatus) }
        default:
            throw KeychainError.status(status)
        }
    }

    static func delete(_ kind: SecretKind, profileID: UUID) throws {
        let status = SecItemDelete(baseQuery(kind, profileID: profileID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.status(status) }
    }

    static func deleteAll(profileID: UUID) {
        for kind in SecretKind.allCases {
            try? delete(kind, profileID: profileID)
        }
    }

    private static func baseQuery(_ kind: SecretKind, profileID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: kind.service,
            kSecAttrAccount as String: profileID.uuidString,
        ]
    }
}
