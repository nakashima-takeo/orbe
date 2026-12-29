import SwiftUI

extension Theme {

  enum GlassLevel { case panel, settings, popup, help }

  enum Glass {
    static func surface(_ l: GlassLevel) -> NSColor {
      switch l {
      case .panel: dynA(light: 0xffffff, lightA: 0.72, dark: 0x1e1a26, darkA: 0.72)
      case .settings: dynA(light: 0xffffff, lightA: 0.85, dark: 0x1e1a26, darkA: 0.85)
      case .popup: dynA(light: 0xffffff, lightA: 0.90, dark: 0x1e1a26, darkA: 0.90)
      case .help: dynA(light: 0xffffff, lightA: 0.92, dark: 0x1e1a26, darkA: 0.92)
      }
    }

    static func border(_ l: GlassLevel) -> NSColor {
      switch l {
      case .panel, .settings: dynA(light: 0x6e5aaa, lightA: 0.12, dark: 0xc7b9eb, darkA: 0.08)
      case .popup, .help: dynA(light: 0x6e5aaa, lightA: 0.14, dark: 0xc7b9eb, darkA: 0.10)
      }
    }

    static func radius(_ l: GlassLevel) -> CGFloat {
      switch l {
      case .panel, .settings, .help: 16
      case .popup: 10
      }
    }

    static let blurPanel: CGFloat = 24

    static let glowPrimary = dynA(
      light: OrbePalette.Chrome.accentLight, lightA: 0.08,
      dark: OrbePalette.Chrome.accentDark, darkA: 0.13)
    static let glowSecondary = dynA(light: 0x1f66c9, lightA: 0.05, dark: 0x85adff, darkA: 0.07)
  }

  enum ElevationLevel { case panel, popup, help, subtle }

  enum WindowPinAura {
    static func blur(isMain: Bool, isDark: Bool) -> CGFloat {
      switch (isMain, isDark) {
      case (true, true): 22
      case (true, false): 20
      case (false, true): 14
      case (false, false): 12
      }
    }

    static let reach: CGFloat = 24
    static let inset: CGFloat = 32

    static let windowCornerRadius: CGFloat = if #available(macOS 26, *) { 16 } else { 10 }
  }

  fileprivate static func rgb(_ hex: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(
      srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
      green: CGFloat((hex >> 8) & 0xff) / 255,
      blue: CGFloat(hex & 0xff) / 255, alpha: a)
  }

  fileprivate static func dynA(light: Int, lightA: CGFloat, dark: Int, darkA: CGFloat) -> NSColor {
    NSColor(name: nil) { ap in
      ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark, darkA) : rgb(light, lightA)
    }
  }
}

extension View {
  func elevation(_ level: Theme.ElevationLevel) -> some View {
    modifier(ElevationModifier(level: level))
  }
}

private struct ElevationModifier: ViewModifier {
  struct Spec {
    let color: Color
    let radius: CGFloat
    let y: CGFloat
  }

  let level: Theme.ElevationLevel
  @Environment(\.colorScheme) private var scheme

  func body(content: Content) -> some View {
    let s = spec
    return content.shadow(color: s.color, radius: s.radius, x: 0, y: s.y)
  }

  private var spec: Spec {
    let shadowTint = Color(.sRGB, red: 90 / 255, green: 70 / 255, blue: 150 / 255, opacity: 1)
    switch (level, scheme) {
    case (.panel, .dark): return Spec(color: .black.opacity(0.5), radius: 30, y: 20)
    case (.panel, _): return Spec(color: shadowTint.opacity(0.22), radius: 30, y: 20)
    case (.popup, .dark): return Spec(color: .black.opacity(0.55), radius: 24, y: 16)
    case (.popup, _): return Spec(color: shadowTint.opacity(0.20), radius: 24, y: 16)
    case (.help, .dark): return Spec(color: .black.opacity(0.6), radius: 30, y: 20)
    case (.help, _): return Spec(color: shadowTint.opacity(0.24), radius: 30, y: 20)
    case (.subtle, .dark): return Spec(color: .black.opacity(0.36), radius: 8, y: 4)
    case (.subtle, _): return Spec(color: shadowTint.opacity(0.13), radius: 7, y: 4)
    }
  }
}
