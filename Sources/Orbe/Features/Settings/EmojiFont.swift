import Foundation

enum EmojiFontMode: String, CaseIterable {
  case noto, apple

  var labelKey: L10nKey {
    switch self {
    case .noto: return .settingsEmojiFontNoto
    case .apple: return .settingsEmojiFontApple
    }
  }
}

extension EmojiFontMode: SettingConvertible {
  init?(settingValue: SettingValue) {
    guard case .string(let raw) = settingValue, let mode = EmojiFontMode(rawValue: raw) else {
      return nil
    }
    self = mode
  }
  var settingValue: SettingValue { .string(rawValue) }
}

enum EmojiPresentationRanges {
  static let ranges: [ClosedRange<UInt32>] = derive()

  static let confValue: String =
    ranges.map { r in
      r.lowerBound == r.upperBound ? hex(r.lowerBound) : "\(hex(r.lowerBound))-\(hex(r.upperBound))"
    }.joined(separator: ",")

  static func contains(_ codepoint: UInt32) -> Bool {
    ranges.contains { $0.contains(codepoint) }
  }

  private static func hex(_ v: UInt32) -> String { String(format: "U+%04X", v) }

  private static func derive() -> [ClosedRange<UInt32>] {
    var out: [ClosedRange<UInt32>] = []
    var start: UInt32?
    var prev: UInt32 = 0
    for cp: UInt32 in 0...0x1FFFF {
      if Unicode.Scalar(cp)?.properties.isEmojiPresentation == true {
        if start == nil { start = cp }
        prev = cp
      } else if let s = start {
        out.append(s...prev)
        start = nil
      }
    }
    if let s = start { out.append(s...prev) }
    return out
  }
}
