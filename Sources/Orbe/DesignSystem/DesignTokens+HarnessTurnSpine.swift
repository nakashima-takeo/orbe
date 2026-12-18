import AppKit
import SwiftUI

/// ハーネスストリーム右端の発言ジャンプバー・ホバー 2 行プレビューカード・着地ハイライトのトークン。
extension Theme.Color {
  /// 通常セグメントの控えめな中立色と、レールホバー中の通常セグメント色。
  static let harnessTurnTickIdle = harnessDynAB(
    light: (0x3a3151, 0.20), dark: (0xc7b9eb, 0.24))
  static let harnessTurnTickHover = harnessDynAB(
    light: (0x3a3151, 0.48), dark: (0xc7b9eb, 0.55))
  /// ジャンプ先発話カードの着地ハイライトの電紫の淡地と枠。
  static let harnessTurnLandingFill = harnessDynAB(
    light: (0x6d43d8, 0.12), dark: (0x9068f0, 0.16))
  static let harnessTurnLandingBorder = harnessDynAB(
    light: (0x6d43d8, 0.42), dark: (0xb18aff, 0.50))
}

extension Theme.Typography {
  /// プレビューカード 1 段目の発言抜粋（sans 11.5・行高 1.45・2 行）。
  static let harnessTurnPreviewTitle = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessTurnPreviewTitleLineHeight: CGFloat = 1.45
  /// プレビューカード 2 段目の識別子・数値（mono 10）と状態語・ステップ数（sans 10）。
  static let harnessTurnPreviewMeta = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let harnessTurnPreviewMetaLabel = NSFont.systemFont(ofSize: 10, weight: .regular)
}

extension Theme.Layout {
  /// レールの配置。視覚線右端と実効ヒット右端をコンテナ右端から固定距離に置き、スクロールバー帯と分離する。
  static let harnessTurnSpineTrailingInset: CGFloat = 16
  static let harnessTurnSpineMinContainerWidth: CGFloat = 520
  static let harnessTurnSpineCompactWidthThreshold: CGFloat = 780
  static let harnessTurnSpineMinContainerHeight: CGFloat = 140
  static let harnessTurnSpineVerticalMargin: CGFloat = 24
  /// セグメント幅（通常・現在位置／状態色・ホバー）とヒット帯の左拡張（通常幅・狭幅）。
  static let harnessTurnSpineBarWidthIdle: CGFloat = 3
  static let harnessTurnSpineBarWidthActive: CGFloat = 4
  static let harnessTurnSpineBarWidthHover: CGFloat = 5
  static let harnessTurnSpineHitPadLeading: CGFloat = 16
  static let harnessTurnSpineHitPadLeadingCompact: CGFloat = 6
  /// セグメントの最小高さ・ギャップ（自然／最小）・親ハンドオフ境界の追加ギャップ（自然／最小）・上下端の移動インジケータ高さ。
  static let harnessTurnSpineSegmentMinHeight: CGFloat = 10
  static let harnessTurnSpineSegmentGap: CGFloat = 5
  static let harnessTurnSpineSegmentMinGap: CGFloat = 3
  static let harnessTurnSpineHandoffGap: CGFloat = 5
  static let harnessTurnSpineHandoffMinGap: CGFloat = 4
  static let harnessTurnSpineOverflowHeight: CGFloat = 14
  /// プレビューカードの幾何。
  static let harnessTurnSpinePreviewWidth: CGFloat = 316
  static let harnessTurnSpinePreviewMinWidth: CGFloat = 200
  static let harnessTurnSpinePreviewTrailingGap: CGFloat = 12
  static let harnessTurnSpinePreviewRadius: CGFloat = 9
  static let harnessTurnSpinePreviewPadX: CGFloat = 11
  static let harnessTurnSpinePreviewPadY: CGFloat = 8
  static let harnessTurnSpinePreviewGapY: CGFloat = 5
  /// 着地ハイライトの枠線幅。
  static let harnessTurnLandingBorderWidth: CGFloat = 1.5
}

extension Theme.Motion {
  /// 着地ハイライトの点灯からフェード完了までの合計時間（Reduce Motion・静止プレビュー時は時間変化なし）。
  static let harnessTurnLandingHighlight: Double = 1.1
}

extension ThemeColors {
  var harnessTurnTickIdle: Color { Color(nsColor: Theme.Color.harnessTurnTickIdle) }
  var harnessTurnTickHover: Color { Color(nsColor: Theme.Color.harnessTurnTickHover) }
  var harnessTurnLandingFill: Color { Color(nsColor: Theme.Color.harnessTurnLandingFill) }
  var harnessTurnLandingBorder: Color { Color(nsColor: Theme.Color.harnessTurnLandingBorder) }
}

extension ThemeFonts {
  var harnessTurnPreviewTitle: Font { Font(Theme.Typography.harnessTurnPreviewTitle as CTFont) }
  var harnessTurnPreviewMeta: Font { Font(Theme.Typography.harnessTurnPreviewMeta as CTFont) }
  var harnessTurnPreviewMetaLabel: Font {
    Font(Theme.Typography.harnessTurnPreviewMetaLabel as CTFont)
  }
}
