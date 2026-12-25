import Foundation

enum SettingValue: Equatable {
  case int(Int)
  case bool(Bool)
  case string(String)
  case stringMap([String: String])
}

protocol SettingConvertible {
  init?(settingValue: SettingValue)
  var settingValue: SettingValue { get }
}

extension Int: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .int(let v) = settingValue else { return nil }
    self = v
  }
  var settingValue: SettingValue { .int(self) }
}

extension Bool: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .bool(let v) = settingValue else { return nil }
    self = v
  }
  var settingValue: SettingValue { .bool(self) }
}

extension String: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .string(let v) = settingValue else { return nil }
    self = v
  }
  var settingValue: SettingValue { .string(self) }
}

extension ThemeMode: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .string(let raw) = settingValue, let mode = ThemeMode(rawValue: raw) else {
      return nil
    }
    self = mode
  }
  var settingValue: SettingValue { .string(rawValue) }
}

extension Dictionary: SettingConvertible where Key == String, Value == String {
  init?(settingValue: SettingValue) {
    guard case .stringMap(let m) = settingValue else { return nil }
    self = m
  }
  var settingValue: SettingValue { .stringMap(self) }
}
