import AppKit
import SwiftUI

/// Home の固定セル・画面（印・入力欄・tips）と、送信で会話の画面へ移る動きのトークン。
extension Theme.Typography {
  static let homeTip = NSFont.systemFont(ofSize: 12)
  /// 札（`Tip`・`Rare tip`）。
  static let homeTipLabel = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let homeTipKey = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

extension Theme.Color {
  static let homeTipLabel = harnessDynAB(light: (0x736b89, 1), dark: (0x8b8397, 1))
  static let homeTipKeyBg = harnessDynAB(light: (0x3a3151, 0.06), dark: (0xffffff, 0.05))
}

extension Theme.Layout {
  /// 固定セルの印の大きさと、左右の余白。
  static let homeCellGlyph: CGFloat = 12
  static let homeCellPadX: CGFloat = 10

  static let homeMarkSize: CGFloat = 48
  /// 印の下端から入力カードの上端まで。
  static let homeMarkBottomGap: CGFloat = 36
  /// 印の背後の光の大きさと、印の上端から光の上端まで。
  static let homeGlowSize = CGSize(width: 800, height: 360)
  static let homeGlowRise: CGFloat = 46
  /// 中身を置いた残りの余白のうち、印の上へ配る割合。
  static let homeTopSpaceShare: CGFloat = 172 / 427

  static let homeTipsMaxWidth: CGFloat = 900
  static let homeTipsMinHeight: CGFloat = 32
  static let homeTipsBottomGap: CGFloat = 22
  /// 画面の左右の端から空ける幅。
  static let homeTipsMarginX: CGFloat = 24
  static let homeTipsPadX: CGFloat = 12
  static let homeTipsPadY: CGFloat = 6
  /// 札と文の間。
  static let homeTipsGap: CGFloat = 10
  /// 折り返した行の間。
  static let homeTipsLineGap: CGFloat = 4
  static let homeTipStar: CGFloat = 10
  static let homeTipStarGap: CGFloat = 5
  /// 文の中のキーの、枠の内側の余白と、前後の文との間。
  static let homeTipKeyPadX: CGFloat = 6
  static let homeTipKeyPadY: CGFloat = 1
  static let homeTipKeyLeadGap: CGFloat = 2
  static let homeTipKeyTrailGap: CGFloat = 4
}

extension Theme.Motion {
  /// Home から会話の画面へ移る動きの全体の時間。
  static let homeExit: Double = 0.6
  static let homeBackdropFade: Double = 0.08
  static let homeCardSlide: Double = 0.44
  static let homeTextRise: Double = 0.42
  static let homeTextRiseDelay: Double = 0.06
  static let homeLiveRowFade: Double = 0.18
  static let homeLiveRowDelay: Double = 0.4
  /// 送信で増えたタブが、幅 0 から伸びる時間。
  static let homeTabArrival: Double = 0.24
  /// tips を替える間隔と、替わった 1 本が現れる時間。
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
