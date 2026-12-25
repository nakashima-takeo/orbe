import Foundation

enum OrbePalette {

  static let termAnsiDark: [Int] = [
    0x4a4452, 0xd16969, 0x81b88b, 0xe2cd6d, 0x569cd6, 0xc586c0, 0x4bbfc7, 0xd4d4d4,
    0x7a7387, 0xf44747, 0x89d185, 0xf5e590, 0x9cdcfe, 0xd9a9d9, 0x4fc1ff, 0xe9e9e9,
  ]

  static let termAnsiLight: [Int] = [
    0x5c5f77, 0xe02d33, 0x279a4d, 0xb17b00, 0x145deb, 0xab3c91, 0x007a8a, 0xacb0be,
    0x64677d, 0xe02d33, 0x279a4d, 0xb17b00, 0x145deb, 0xab3c91, 0x007a8a, 0xbcc0cc,
  ]

  struct Terminal {
    let background: Int
    let foreground: Int
    let cursorColor: Int
    let cursorText: Int
    let selectionBackground: Int
    let selectionForeground: Int
  }

  static let terminalDark = Terminal(
    background: 0x171420, foreground: 0xe6e1f0, cursorColor: 0x9068f0,
    cursorText: 0x171420, selectionBackground: 0x264f78, selectionForeground: 0xeaddc7)

  static let terminalLight = Terminal(
    background: 0xfcfbfe, foreground: 0x3a3151, cursorColor: 0x6d43d8,
    cursorText: 0xfcfbfe, selectionBackground: 0xc9d9f2, selectionForeground: 0x3a3151)

  enum Chrome {
    static let backgroundDark = terminalDark.background
    static let backgroundLight = terminalLight.background
    static let foregroundDark = terminalDark.foreground
    static let foregroundLight = terminalLight.foreground
    static let accentDark = terminalDark.cursorColor
    static let accentLight = terminalLight.cursorColor
    static let yellowDark = termAnsiDark[Slot.yellow]
    static let yellowLight = termAnsiLight[Slot.yellow]
  }

  private enum Slot {
    static let yellow = 3
  }

  static let inkSlots: Set<Int> = [1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14]

  static let structuralSlots: Set<Int> = [0, 7, 15]

  static let aaExemptDark: Set<Int> = [8]
  static let aaExemptLight: Set<Int> = [1, 2, 3, 9, 10, 11]

  enum Mode {
    case dark, light
  }

  static func renderConf(_ mode: Mode) -> String {
    let ansi = mode == .dark ? termAnsiDark : termAnsiLight
    let term = mode == .dark ? terminalDark : terminalLight
    var lines = [confHeader(mode)]
    for (slot, color) in ansi.enumerated() {
      lines.append("palette = \(slot)=#\(hex(color))")
    }
    lines.append("background = \(hex(term.background))")
    lines.append("foreground = \(hex(term.foreground))")
    lines.append("cursor-color = \(hex(term.cursorColor))")
    lines.append("cursor-text = \(hex(term.cursorText))")
    lines.append("selection-background = \(hex(term.selectionBackground))")
    lines.append("selection-foreground = \(hex(term.selectionForeground))")
    return lines.joined(separator: "\n") + "\n"
  }

  private static func hex(_ color: Int) -> String {
    String(format: "%06x", color)
  }

  private static func confHeader(_ mode: Mode) -> String {
    switch mode {
    case .dark:
      return """
        # Orbe 端末テーマ（ダーク）— 16 色＋bg/fg/cursor/selection。
        # OrbePalette.swift（識別色 SSOT）が生成。手編集不可（swift test が drift 検出）。
        # 16 色は VS Code Dark+ のシンタックストークン色を ANSI スロットへ再配置した確定配色値。
        # カーソル＝ブランド accent。
        """
    case .light:
      return """
        # Orbe 端末テーマ（ライト）— 16 色＋bg/fg/cursor/selection。
        # OrbePalette.swift（識別色 SSOT）が生成。手編集不可（swift test が drift 検出）。
        # 無彩色ランプ 0/7/15 は Catppuccin Latte 由来（8 のみ AA 是正）。有彩色 1–6 は light 向けの
        # 確定配色値（bright 9–14 は 1–6 のミラー）。
        """
    }
  }

  static func contrastRatio(_ foreground: Int, _ background: Int) -> Double {
    let lf = relativeLuminance(foreground)
    let lb = relativeLuminance(background)
    return (max(lf, lb) + 0.05) / (min(lf, lb) + 0.05)
  }

  private static func relativeLuminance(_ color: Int) -> Double {
    let r = linear((color >> 16) & 0xff)
    let g = linear((color >> 8) & 0xff)
    let b = linear(color & 0xff)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b
  }

  private static func linear(_ channel: Int) -> Double {
    let c = Double(channel) / 255
    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
  }
}
