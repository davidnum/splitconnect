import Foundation

struct AuthChoice: Identifiable, Hashable {
    let name: String
    let label: String
    var id: String { name }
}

struct AuthField: Identifiable, Hashable {
    enum Kind: Hashable {
        case text
        case password
        case select([AuthChoice])
    }

    let name: String
    let label: String
    let kind: Kind
    var value: String
    var id: String { name }
}

struct AuthFormPrompt: Identifiable {
    let id = UUID()
    let profileName: String
    let banner: String?
    let message: String?
    let error: String?
    var fields: [AuthField]
    let groupChoices: [AuthChoice]
    var selectedGroup: String?
    let offersPasswordSaving: Bool
    var savePassword: Bool
}

struct AuthFormResponse {
    var values: [String: String]
    var selectedGroup: String?
    var savePassword: Bool
}

struct CertTrustPrompt: Identifiable {
    let id = UUID()
    let profileName: String
    let host: String
    let reason: String
    let hash: String
    let details: String
    let isKeyChange: Bool
}

enum CertTrustDecision {
    case reject
    case trustOnce
    case trustAlways
}
