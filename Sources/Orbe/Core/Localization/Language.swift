import Foundation

enum Language: String, CaseIterable, Sendable {
  case ja
  case en

  static var systemDefault: Language {
    resolve(preferred: Locale.preferredLanguages.first)
  }

  static func resolve(preferred code: String?) -> Language {
    (code ?? "en").hasPrefix("ja") ? .ja : .en
  }

  var displayName: String {
    switch self {
    case .ja: return "日本語"
    case .en: return "English"
    }
  }

  var dateLocale: Locale {
    switch self {
    case .ja: return Locale(identifier: "ja_JP")
    case .en: return Locale(identifier: "en_US")
    }
  }
}
