import Foundation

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
  init?(settingValue: SettingValue) {
    guard case .stringMap(let map) = settingValue,
      let file = map["file"], !file.isEmpty, !file.contains("/"), file != "..",
      let duration = map["duration"].flatMap(Double.init), duration > 0, duration.isFinite
    else { return nil }
    self.init(file: file, name: map["name"] ?? file, duration: duration)
  }

  var settingValue: SettingValue {
    .stringMap(["file": file, "name": name, "duration": String(format: "%.3f", duration)])
  }
}
