import Foundation
import OrbeSound

struct CustomSoundSource: Equatable {
  let file: String
  let name: String
  let duration: Double

  init(file: String, name: String, duration: Double) {
    self.file = file
    self.name = name
    self.duration = (duration * 1000).rounded() / 1000
  }

  static func sanitizedDisplayName(_ raw: String, fallback file: String) -> String {
    if SettingDomain.isNonEmptySingleLine(raw) { return raw }
    let sanitized = TextSanitizer.sanitizeTitle(raw)
    return SettingDomain.isNonEmptySingleLine(sanitized) ? sanitized : file
  }
}

extension CustomSoundSource: SettingConvertible {
  static let jsonKeys = ["file", "name", "duration"]
  static let jsonKeySet = Set(jsonKeys)

  init?(settingValue: SettingValue) {
    self.init(settingValue: settingValue) { map, file in
      let name = map["name"] ?? file
      return SettingDomain.isNonEmptySingleLine(name) ? name : nil
    }
  }

  init?(decodingSettingValue settingValue: SettingValue) {
    self.init(settingValue: settingValue) { map, file in
      map["name"].map { Self.sanitizedDisplayName($0, fallback: file) } ?? file
    }
  }

  private init?(
    settingValue: SettingValue, displayName: ([String: String], String) -> String?
  ) {
    guard case .stringMap(let map) = settingValue,
      let file = map["file"], CustomSoundStore.isValidFileName(file),
      let rawDuration = map["duration"].flatMap(Double.init), rawDuration.isFinite,
      let name = displayName(map, file)
    else { return nil }
    self.init(file: file, name: name, duration: rawDuration)
    guard duration.isFinite, duration > 0, duration <= SoundImport.maxDuration else { return nil }
  }

  var settingValue: SettingValue {
    .stringMap(["file": file, "name": name, "duration": String(format: "%.3f", duration)])
  }
}
