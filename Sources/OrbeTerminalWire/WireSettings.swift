import OrbeTerminalCore

package struct WireLaunchSettings: Codable {
  package var value: TerminalLaunchSettings

  private enum CodingKeys: CodingKey {
    case scrollbackByteLimit, scrollbackLineLimit, graphemeWidth
  }

  package init(value: TerminalLaunchSettings) {
    self.value = value
  }

  package init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let fallback = TerminalLaunchSettings.fallback
    value = TerminalLaunchSettings(
      scrollbackByteLimit: content.value(.scrollbackByteLimit, or: fallback.scrollbackByteLimit),
      scrollbackLineLimit: content.value(.scrollbackLineLimit, or: fallback.scrollbackLineLimit),
      graphemeWidth: content.named(.graphemeWidth, or: fallback.graphemeWidth))
  }

  package func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    // 上限が無いことは null で表す。項目が無いときは既定の上限になる。
    try content.encode(value.scrollbackByteLimit, forKey: .scrollbackByteLimit)
    try content.encode(value.scrollbackLineLimit, forKey: .scrollbackLineLimit)
    try content.encode(value.graphemeWidth.wireName, forKey: .graphemeWidth)
  }
}

package struct WireSettings: Codable {
  package var value: TerminalSettings

  private enum CodingKeys: CodingKey {
    case colorScheme, foreground, background, cursorColor, palette, cursorStyle, cursorBlink
    case imageStorageLimit, imageTemporaryDirectory, reportsTitle, reportsChecksum
    case checksumExtension, allowsClipboardWrite, ghosttyVersion
  }

  package init(value: TerminalSettings) {
    self.value = value
  }

  package init(from decoder: any Decoder) throws {
    let content = try decoder.container(keyedBy: CodingKeys.self)
    let fallback = TerminalSettings.fallback
    func color(_ key: CodingKeys, or fallback: TerminalSettings.Color) -> TerminalSettings.Color {
      content.value(key, or: WireColor(value: fallback)).value
    }
    let palette = content.value(.palette, or: [WireColor]()).map(\.value)
    let cursorColor: WireColor? = content.value(.cursorColor, or: nil)
    value = TerminalSettings(
      colorScheme: content.named(.colorScheme, or: fallback.colorScheme),
      foreground: color(.foreground, or: fallback.foreground),
      background: color(.background, or: fallback.background),
      cursorColor: cursorColor?.value,
      palette: palette.count == TerminalSettings.paletteCount ? palette : fallback.palette,
      cursorStyle: content.named(.cursorStyle, or: fallback.cursorStyle),
      cursorBlink: content.named(.cursorBlink, or: fallback.cursorBlink),
      imageStorageLimit: content.value(.imageStorageLimit, or: fallback.imageStorageLimit),
      imageTemporaryDirectory: content.value(
        .imageTemporaryDirectory, or: fallback.imageTemporaryDirectory),
      reportsTitle: content.value(.reportsTitle, or: fallback.reportsTitle),
      reportsChecksum: content.value(.reportsChecksum, or: fallback.reportsChecksum),
      checksumExtension: content.value(.checksumExtension, or: fallback.checksumExtension),
      allowsClipboardWrite: content.value(
        .allowsClipboardWrite, or: fallback.allowsClipboardWrite),
      ghosttyVersion: content.value(.ghosttyVersion, or: fallback.ghosttyVersion))
  }

  package func encode(to encoder: any Encoder) throws {
    var content = encoder.container(keyedBy: CodingKeys.self)
    try content.encode(value.colorScheme.wireName, forKey: .colorScheme)
    try content.encode(WireColor(value: value.foreground), forKey: .foreground)
    try content.encode(WireColor(value: value.background), forKey: .background)
    try content.encodeIfPresent(value.cursorColor.map(WireColor.init), forKey: .cursorColor)
    try content.encode(value.palette.map(WireColor.init), forKey: .palette)
    try content.encode(value.cursorStyle.wireName, forKey: .cursorStyle)
    try content.encode(value.cursorBlink.wireName, forKey: .cursorBlink)
    try content.encode(value.imageStorageLimit, forKey: .imageStorageLimit)
    try content.encode(value.imageTemporaryDirectory, forKey: .imageTemporaryDirectory)
    try content.encode(value.reportsTitle, forKey: .reportsTitle)
    try content.encode(value.reportsChecksum, forKey: .reportsChecksum)
    try content.encode(value.checksumExtension, forKey: .checksumExtension)
    try content.encode(value.allowsClipboardWrite, forKey: .allowsClipboardWrite)
    try content.encode(value.ghosttyVersion, forKey: .ghosttyVersion)
  }
}

struct WireColor: Codable {
  var value: TerminalSettings.Color

  init(value: TerminalSettings.Color) {
    self.value = value
  }

  init(from decoder: any Decoder) throws {
    let content = try decoder.singleValueContainer()
    let text = try content.decode(String.self)
    guard text.utf8.count == 7, text.hasPrefix("#"),
      let packed = UInt32(text.dropFirst(), radix: 16)
    else { throw DecodingError.dataCorruptedError(in: content, debugDescription: "#rrggbb") }
    value = TerminalSettings.Color(packed)
  }

  func encode(to encoder: any Encoder) throws {
    let packed =
      UInt32(value.red) << 16 | UInt32(value.green) << 8 | UInt32(value.blue)
    let digits = String(packed, radix: 16)
    var content = encoder.singleValueContainer()
    try content.encode("#" + String(repeating: "0", count: 6 - digits.count) + digits)
  }
}

extension TerminalSettings.Color {
  fileprivate init(_ packed: UInt32) {
    self.init(
      red: UInt8(truncatingIfNeeded: packed >> 16), green: UInt8(truncatingIfNeeded: packed >> 8),
      blue: UInt8(truncatingIfNeeded: packed))
  }
}

extension TerminalLaunchSettings {
  package static let fallback = TerminalLaunchSettings(
    scrollbackByteLimit: 50_000_000, scrollbackLineLimit: nil, graphemeWidth: .unicode)
}

extension TerminalSettings {
  package static let fallback = TerminalSettings(
    colorScheme: .dark, foreground: Color(0xffffff), background: Color(0x282c34),
    cursorColor: nil, palette: fallbackPalette, cursorStyle: .block, cursorBlink: .unset,
    imageStorageLimit: 320_000_000, imageTemporaryDirectory: "/tmp", reportsTitle: false,
    reportsChecksum: false, checksumExtension: 0, allowsClipboardWrite: true, ghosttyVersion: "")

  private static var fallbackPalette: [Color] {
    let named: [UInt32] = [
      0x1d1f21, 0xcc6666, 0xb5bd68, 0xf0c674, 0x81a2be, 0xb294bb, 0x8abeb7, 0xc5c8c6,
      0x666666, 0xd54e53, 0xb9ca4a, 0xe7c547, 0x7aa6da, 0xc397d8, 0x70c0b1, 0xeaeaea,
    ]
    let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
    let cube = levels.flatMap { red in
      levels.flatMap { green in levels.map { Color(red: red, green: green, blue: $0) } }
    }
    let grays = stride(from: UInt8(8), through: 238, by: 10).map {
      Color(red: $0, green: $0, blue: $0)
    }
    return named.map { Color($0) } + cube + grays
  }
}

extension TerminalSettings.ColorScheme: WireNamed {
  var wireName: String {
    switch self {
    case .light: "light"
    case .dark: "dark"
    }
  }
}

extension TerminalSettings.CursorStyle: WireNamed {
  var wireName: String {
    switch self {
    case .bar: "bar"
    case .block: "block"
    case .underline: "underline"
    case .hollowBlock: "hollowBlock"
    }
  }
}

extension TerminalSettings.CursorBlink: WireNamed {
  var wireName: String {
    switch self {
    case .unset: "unset"
    case .blinking: "blinking"
    case .steady: "steady"
    }
  }
}

extension TerminalLaunchSettings.GraphemeWidth: WireNamed {
  var wireName: String {
    switch self {
    case .unicode: "unicode"
    case .legacy: "legacy"
    }
  }
}
