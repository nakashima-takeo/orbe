import Foundation

protocol PreferenceStoring: AnyObject {
  func bool(forKey key: String) -> Bool?
  func registerDefault(_ value: Bool, forKey key: String)
  func set(_ value: Bool, forKey key: String)
  func string(forKey key: String) -> String?
}

final class SystemPreferences: PreferenceStoring {
  func bool(forKey key: String) -> Bool? {
    UserDefaults.standard.object(forKey: key) as? Bool
  }

  func registerDefault(_ value: Bool, forKey key: String) {
    UserDefaults.standard.register(defaults: [key: value])
  }

  func set(_ value: Bool, forKey key: String) {
    UserDefaults.standard.set(value, forKey: key)
  }

  func string(forKey key: String) -> String? {
    UserDefaults.standard.string(forKey: key)
  }
}

enum AppPreferences {
  nonisolated(unsafe) static var current: any PreferenceStoring = SystemPreferences()
}
