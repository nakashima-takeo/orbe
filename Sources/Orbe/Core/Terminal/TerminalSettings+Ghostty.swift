import Foundation
import GhosttyKit
import OrbeTerminalCore

struct HostTerminalSettings: Equatable {
  enum CloseConfirmation {
    case never
    case unlessAtPrompt
    case always
  }

  let atLaunch: TerminalLaunchSettings
  let whileRunning: TerminalSettings
  let title: String?
  let staysOpenAfterExit: Bool
  let closeConfirmation: CloseConfirmation
  private let failedLaunchMilliseconds: UInt64

  init(_ config: ghostty_config_t, colorScheme: TerminalSettings.ColorScheme) {
    atLaunch = TerminalLaunchSettings(config)
    whileRunning = TerminalSettings(config, colorScheme: colorScheme)
    let reader = ConfigReader(config)
    let noTitle: UnsafePointer<CChar>? = nil
    title = reader.value("title", noTitle)?.map { String(cString: $0) }
    staysOpenAfterExit = reader.required("wait-after-command", false)
    closeConfirmation =
      switch reader.name("confirm-close-surface") {
      case "false": .never
      case "always": .always
      default: .unlessAtPrompt
      }
    failedLaunchMilliseconds = UInt64(
      reader.required("abnormal-command-exit-runtime", CUnsignedInt(0)))
  }

  func needsConfirmClose(isAtPrompt: Bool) -> Bool {
    switch closeConfirmation {
    case .never: false
    case .unlessAtPrompt: !isAtPrompt
    case .always: true
    }
  }

  func staysOpen(after exit: ShellExit) -> Bool {
    staysOpenAfterExit || exit.runtimeInMilliseconds <= failedLaunchMilliseconds
  }
}

extension TerminalLaunchSettings {
  init(_ config: ghostty_config_t) {
    let config = ConfigReader(config)
    self.init(
      scrollbackByteLimit: config.value("scrollback-limit-bytes", UInt(0)),
      scrollbackLineLimit: config.value("scrollback-limit-lines", UInt(0)),
      graphemeWidth: config.name("grapheme-width-method") == "unicode" ? .unicode : .legacy)
  }
}

extension TerminalSettings {
  init(_ config: ghostty_config_t, colorScheme: ColorScheme) {
    let config = ConfigReader(config)
    self.init(
      colorScheme: colorScheme,
      foreground: Color(config.required("foreground", ghostty_config_color_s())),
      background: Color(config.required("background", ghostty_config_color_s())),
      cursorColor: config.value("cursor-color", ghostty_config_color_s()).map(Color.init),
      palette: Self.colors(config.required("palette", ghostty_config_palette_s())),
      cursorStyle: CursorStyle(ghosttyName: config.name("cursor-style")),
      cursorBlink: CursorBlink(config.value("cursor-style-blink", false)),
      imageStorageLimit: UInt64(config.required("image-storage-limit", CUnsignedInt(0))),
      imageTemporaryDirectory: Self.ghosttyTemporaryDirectory,
      reportsTitle: config.required("title-report", false),
      reportsChecksum: config.required("vt-xt-checksum-report", false),
      checksumExtension: Self.checksumExtension(
        config.required("vt-xt-checksum-extension", CUnsignedInt(0))),
      allowsClipboardWrite: config.name("clipboard-write") != "deny",
      ghosttyVersion: Self.ghosttyVersion)
  }

  private static func colors(_ palette: ghostty_config_palette_s) -> [Color] {
    withUnsafeBytes(of: palette.colors) {
      $0.bindMemory(to: ghostty_config_color_s.self).map(Color.init)
    }
  }

  // GhosttyKit の設定と XTCHECKSUM は、下位 3 ビットの意味が逆になる。
  private static func checksumExtension(_ configured: CUnsignedInt) -> UInt8 {
    UInt8(configured ^ 0b111)
  }

  private static var ghosttyTemporaryDirectory: String {
    let environment = ProcessInfo.processInfo.environment
    let path = environment["TMPDIR"] ?? environment["TMP"] ?? "/tmp"
    let trimmed = String(path.reversed().drop { $0 == "/" }.reversed())
    // ghostty は空のまま使うが、空を渡したときの扱いは GhosttyVt の契約に無い。/tmp なら、読み込めるファイルの場所が ghostty と同じになる。
    return trimmed.isEmpty ? "/tmp" : trimmed
  }

  static var ghosttyCommit: String? {
    let parts = ghosttyVersion.split(separator: "+", maxSplits: 1)
    return parts.count > 1 ? String(parts[1]) : nil
  }

  private static var ghosttyVersion: String {
    let info = ghostty_info()
    let version = UnsafeRawBufferPointer(start: info.version, count: Int(info.version_len))
    return String(bytes: version, encoding: .utf8) ?? ""
  }
}

extension TerminalSettings.Color {
  fileprivate init(_ color: ghostty_config_color_s) {
    self.init(red: color.r, green: color.g, blue: color.b)
  }
}

extension TerminalSettings.CursorStyle {
  fileprivate init(ghosttyName: String) {
    switch ghosttyName {
    case "bar": self = .bar
    case "underline": self = .underline
    case "block_hollow": self = .hollowBlock
    default: self = .block
    }
  }
}

extension TerminalSettings.CursorBlink {
  fileprivate init(_ configured: Bool?) {
    self = configured.map { $0 ? .blinking : .steady } ?? .unset
  }
}

private struct ConfigReader {
  private let config: ghostty_config_t

  init(_ config: ghostty_config_t) {
    self.config = config
  }

  func value<Value: BitwiseCopyable>(_ key: String, _ initial: Value) -> Value? {
    var value = initial
    let hasValue = withUnsafeMutableBytes(of: &value) {
      ghostty_config_get(config, $0.baseAddress, key, UInt(key.utf8.count))
    }
    return hasValue ? value : nil
  }

  func required<Value: BitwiseCopyable>(_ key: String, _ initial: Value) -> Value {
    guard let value = value(key, initial) else {
      preconditionFailure("ghostty の設定 \(key) に値が無い")
    }
    return value
  }

  func name(_ key: String) -> String {
    let none: UnsafePointer<CChar>? = nil
    return String(cString: required(key, none)!)
  }
}
