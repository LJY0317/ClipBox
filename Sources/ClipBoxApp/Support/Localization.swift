import Foundation
import Observation

enum AppLanguage: String, CaseIterable, Identifiable {
    case korean = "ko"
    case english = "en"

    var id: String { rawValue }
    var nativeName: String { self == .korean ? "한국어" : "English" }
    var locale: Locale { Locale(identifier: self == .korean ? "ko_KR" : "en_US") }
}

@MainActor @Observable
final class LanguageSettings {
    static let shared = LanguageSettings()
    private static let key = "ClipBoxAppLanguage"

    var current: AppLanguage {
        didSet { UserDefaults.standard.set(current.rawValue, forKey: Self.key) }
    }

    private init() {
        current = UserDefaults.standard.string(forKey: Self.key).flatMap(AppLanguage.init) ?? .korean
    }
}

/// Text in the language chosen in Settings. Views that call it update when the choice changes.
@MainActor
func tr(_ korean: String, _ english: String) -> String {
    LanguageSettings.shared.current == .korean ? korean : english
}
