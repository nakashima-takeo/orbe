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
}

extension CustomSoundSource: SettingConvertible {
  static let jsonKeys = ["file", "name", "duration"]
  static let jsonKeySet = Set(jsonKeys)

  init?(settingValue: SettingValue) {
    guard case .stringMap(let map) = settingValue,
      let file = map["file"], CustomSoundStore.isValidFileName(file),
      let rawDuration = map["duration"].flatMap(Double.init), rawDuration.isFinite
    else { return nil }
    let name = map["name"] ?? file
    guard SettingDomain.isNonEmptySingleLine(name) else { return nil }
    self.init(file: file, name: name, duration: rawDuration)
    guard duration.isFinite, duration > 0, duration <= SoundImport.maxDuration else { return nil }
  }

  var settingValue: SettingValue {
    .stringMap(["file": file, "name": name, "duration": String(format: "%.3f", duration)])
  }
}
