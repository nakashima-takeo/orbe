import SwiftUI

enum Palette {
  static let base = Color(hex: 0x171420)
  static let text = Color(hex: 0xE6E1F0)
  static let textSecondary = Color(hex: 0xB8AFC4)
  static let textMuted = Color(hex: 0x9A92A8)
  static let textPrompt = Color(hex: 0xF2EEFC)
  static let count = Color(hex: 0xCAD3F5)
  static let accent = Color(hex: 0x9068F0)
  static let accentBright = Color(hex: 0xB18AFF)
  static let onAccent = Color(hex: 0x171420)
  static let line = Color(hex: 0xC7B9EB, opacity: 0.14)
  static let surface = Color.white.opacity(0.05)
  static let surfaceFaint = Color.white.opacity(0.035)
  static let surfaceCode = Color.white.opacity(0.07)
  static let field = Color.white.opacity(0.08)
  static let selection = accent.opacity(0.22)
  static let inputBorder = Color(hex: 0x9A76F5, opacity: 0.55)
  static let composer = Color(hex: 0x1F1B2C)
  static let queue = Color(hex: 0x17141F)
  static let notice = Color(hex: 0x2D2840)
  static let danger = Color(hex: 0xEE9A9A)
  static let waiting = Color(hex: 0xEEC25A)
  static let done = Color(hex: 0x82D894)
  static let doneCheck = Color(hex: 0x0A0A0A, opacity: 0.7)
  static let working = Color(hex: 0x85ADFF)
  static let idle = Color(hex: 0x9A92C8)
  static let added = Color(hex: 0x5EA8FF)
  static let removed = Color(hex: 0xF0883E)
}

extension Color {
  init(hex: UInt32, opacity: Double = 1) {
    self.init(
      .sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
      blue: Double(hex & 0xFF) / 255, opacity: opacity)
  }
}
