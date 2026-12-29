import AppKit

enum ThemeMode: String, Codable, Equatable {
  case auto, dark, light

  init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    self = ThemeMode(rawValue: raw) ?? .auto
  }

  var appearance: NSAppearance? {
    switch self {
    case .auto: return nil
    case .dark: return NSAppearance(named: .darkAqua)
    case .light: return NSAppearance(named: .aqua)
    }
  }

  var label: String {
    switch self {
    case .auto: return "Auto"
    case .dark: return "Dark"
    case .light: return "Light"
    }
  }
}
