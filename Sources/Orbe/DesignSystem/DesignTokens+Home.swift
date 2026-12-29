import AppKit
import SwiftUI

extension Theme.Typography {
  static let homeTip = NSFont.systemFont(ofSize: 12)
  static let homeTipLabel = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let homeTipKey = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

extension Theme.Color {
  static let homeTipLabel = harnessDynAB(light: (0x736b89, 1), dark: (0x8b8397, 1))
  static let homeTipKeyBg = harnessDynAB(light: (0x3a3151, 0.06), dark: (0xffffff, 0.05))
}

extension Theme.Layout {
  static let homeCellGlyph: CGFloat = 12
  static let homeCellPadX: CGFloat = 10

  static let homeMarkSize: CGFloat = 48
  static let homeMarkBottomGap: CGFloat = 36
  static let homeGlowWidth: CGFloat = 800
  static let homeGlowHeight: CGFloat = 360
  static let homeGlowRise: CGFloat = 46
  static let homeTopSpaceShare: CGFloat = 172 / 427

  static let homeTipsMaxWidth: CGFloat = 900
  static let homeTipsMinHeight: CGFloat = 32
  static let homeTipsBottomGap: CGFloat = 22
  static let homeTipsMarginX: CGFloat = 24
  static let homeTipsPadX: CGFloat = 12
  static let homeTipsPadY: CGFloat = 6
  static let homeTipsGap: CGFloat = 10
  static let homeTipsLineGap: CGFloat = 4
  static let homeTipStar: CGFloat = 10
  static let homeTipStarGap: CGFloat = 5
  static let homeTipKeyPadX: CGFloat = 6
  static let homeTipKeyPadY: CGFloat = 1
  static let homeTipKeyLeadGap: CGFloat = 2
  static let homeTipKeyTrailGap: CGFloat = 4
}

extension Theme.Motion {
  static let homeExit: Double = 0.6
  static let homeBackdropFade: Double = 0.08
  static let homeCardSlide: Double = 0.44
  static let homeTextRise: Double = 0.42
  static let homeTextRiseDelay: Double = 0.06
  static let homeLiveRowFade: Double = 0.18
  static let homeLiveRowDelay: Double = 0.4
  static let homeTabArrival: Double = 0.24
  static let homeTipInterval: Double = 8
  static let homeTipFade: Double = 0.36
}

extension ThemeFonts {
  var homeTip: Font { Font(Theme.Typography.homeTip as CTFont) }
  var homeTipLabel: Font { Font(Theme.Typography.homeTipLabel as CTFont) }
  var homeTipKey: Font { Font(Theme.Typography.homeTipKey as CTFont) }
}

extension ThemeColors {
  var homeTipLabel: Color { Color(nsColor: Theme.Color.homeTipLabel) }
  var homeTipKeyBg: Color { Color(nsColor: Theme.Color.homeTipKeyBg) }
}
