import Foundation
import Security

/// The in-app assistant speaks the OpenAI chat-completions API. DeepSeek uses the same wire format, so a preset
/// covers it and a custom endpoint covers every other OpenAI-compatible service.
enum AIProvider: String, CaseIterable {
    case deepSeek = "DeepSeek"
    case compatible = "OpenAI Compatible"

    var endpoint: String {
        switch self {
        case .deepSeek: return "https://api.deepseek.com/v1/chat/completions"
        case .compatible: return "https://api.openai.com/v1/chat/completions"
        }
    }

    var model: String {
        switch self {
        case .deepSeek: return "deepseek-chat"
        case .compatible: return "gpt-4o-mini"
        }
    }
}

enum AISettings {
    static let providerKey = "ai.provider"
    static let endpointKey = "ai.endpoint"
    static let modelKey = "ai.model"
    static let panelVisibleKey = "ai.panel.visible"

    static var provider: AIProvider {
        get { UserDefaults.standard.string(forKey: providerKey).flatMap(AIProvider.init(rawValue:)) ?? .deepSeek }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
    }

    static var endpoint: String {
        get {
            let saved = UserDefaults.standard.string(forKey: endpointKey) ?? ""
            return saved.isEmpty ? provider.endpoint : saved
        }
        set { UserDefaults.standard.set(newValue, forKey: endpointKey) }
    }

    static var model: String {
        get {
            let saved = UserDefaults.standard.string(forKey: modelKey) ?? ""
            return saved.isEmpty ? provider.model : saved
        }
        set { UserDefaults.standard.set(newValue, forKey: modelKey) }
    }
}

/// The token stays in the app's private Keychain item, never in UserDefaults or a project file.
enum AIKeychain {
    private static let service = "com.wonderassembly.compositor.ai-token"
    private static let account = "default"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func token() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String) {
        delete()
        guard !token.isEmpty else { return }
        var request = query
        request[kSecValueData as String] = Data(token.utf8)
        request[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(request as CFDictionary, nil)
    }

    static func delete() {
        SecItemDelete(query as CFDictionary)
    }
}
