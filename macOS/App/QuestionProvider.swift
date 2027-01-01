import Foundation
import MeetDocsCore
import Security

@MainActor
enum QuestionProvider: String {
    case lmStudio, openAI

    private static let providerKey = "QuestionProvider"
    private static let studioModelKey = "LMStudioModel"

    var clarificationKey: String { "Clarifications." + rawValue }

    var clarificationsEnabled: Bool {
        UserDefaults.standard.object(forKey: clarificationKey) as? Bool ?? (self == .lmStudio)
    }

    static var saved: Self {
        UserDefaults.standard.string(forKey: providerKey).flatMap(Self.init(rawValue:)) ?? .lmStudio
    }

    static var studioModel: String {
        UserDefaults.standard.string(forKey: studioModelKey) ?? ""
    }

    func saveSelection(studioModel: String) {
        if self == .lmStudio {
            UserDefaults.standard.set(studioModel.trimmingCharacters(in: .whitespacesAndNewlines),
                                      forKey: Self.studioModelKey)
        }
        UserDefaults.standard.set(rawValue, forKey: Self.providerKey)
    }

    func makeSession() throws -> any QuestionSession {
        let credential = try readCredential()
        switch self {
        case .lmStudio: return try StudioSession(configuration: .init(model: Self.studioModel, token: credential))
        case .openAI: return try OpenAIQuestionSession(apiKey: credential)
        }
    }

    enum KeychainError: LocalizedError {
        case read, write

        var errorDescription: String? {
            switch self {
            case .read: "キーチェーンから質問判定の認証情報を読み出せませんでした。"
            case .write: "キーチェーンに質問判定の認証情報を保存できませんでした。"
            }
        }
    }

    private var credentialQuery: [String: Any] {
        let service = self == .lmStudio ? "Meet Docs LM Studio" : "Meet Docs OpenAI API"
        return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                kSecAttrAccount as String: "local"]
    }

    func readCredential() throws -> String {
        if isUITestApp { return "" }
        var result: CFTypeRef?
        var lookup = credentialQuery
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError.read }
        return String(decoding: data, as: UTF8.self)
    }

    func storeCredential(_ credential: String) throws {
        if isUITestApp { return }
        let query = credentialQuery
        if credential.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.write }
            return
        }
        let data = [kSecValueData as String: Data(credential.utf8)]
        let status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw KeychainError.write }
        let item = query.merging(data) { _, new in new }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw KeychainError.write }
    }
}
