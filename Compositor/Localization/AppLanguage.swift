import Foundation

/// Lets a Chinese speaker force Simplified Chinese even when macOS itself is in another language.
/// `AppleLanguages` is read at launch, so a change takes effect on the next launch.
enum AppLanguage: String, CaseIterable {
    case system = "System"
    case chinese = "简体中文"
    case english = "English"

    static let defaultsKey = "compositor.language"

    private var preferredLanguages: [String]? {
        switch self {
        case .system: return nil
        case .chinese: return ["zh-Hans", "en"]
        case .english: return ["en"]
        }
    }

    static var saved: AppLanguage {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(AppLanguage.init(rawValue:)) ?? .system
    }

    static func applySaved() { apply(saved) }

    static func apply(_ language: AppLanguage) {
        if let languages = language.preferredLanguages {
            UserDefaults.standard.set(languages, forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
    }
}
