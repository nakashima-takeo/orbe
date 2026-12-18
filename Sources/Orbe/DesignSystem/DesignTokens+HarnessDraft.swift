import AppKit
import SwiftUI

/// ハーネスの 0 ターン目ドラフト画面（中央見出し・3 CLI 溝切替・異常時の 1 行案内）のトークンと、
/// ドラフト・ストリーム共通の `/` 補完の最小高、初回接続失敗・一時エラー共通のバナーの閉じる印。
extension Theme.Color {
  /// 3 CLI 溝切替の溝地と、溝の上端に落とす 1px の内側の影。
  static let harnessDraftGrooveBg = harnessDynAB(
    light: (0x3a3151, 0.055), dark: (0x08060c, 0.32))
  static let harnessDraftGrooveInset = harnessDynAB(
    light: (0x3a3151, 0.12), dark: (0x000000, 0.40))
  /// 選択中の項目の地・上端のハイライト・下に落とす微小な影。
  static let harnessDraftGrooveActiveBg = harnessDynAB(
    light: (0xffffff, 0.92), dark: (0xffffff, 0.10))
  static let harnessDraftGrooveActiveHighlight = harnessDynAB(
    light: (0xffffff, 0), dark: (0xffffff, 0.09))
  static let harnessDraftGrooveActiveShadow = harnessDynAB(
    light: (0x3a3151, 0.12), dark: (0x000000, 0.35))
}

extension Theme.Typography {
  /// 中央見出し「新しい会話」（sans 17 semibold）。
  static let harnessDraftHeading = NSFont.systemFont(ofSize: 17, weight: .semibold)
  /// 3 CLI 溝切替の項目（mono 11.5。選択中は medium）。
  static let harnessDraftGrooveItem = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let harnessDraftGrooveItemActive = NSFont.monospacedSystemFont(
    ofSize: 11.5, weight: .medium)
  /// 溝切替の下の 1 行案内（sans 11.5）。
  static let harnessDraftNotice = NSFont.systemFont(ofSize: 11.5, weight: .regular)
}

extension Theme.Layout {
  /// 画面上下の最小余白と、視覚的な中心をやや上へ寄せる下側の余白の上限。
  static let harnessDraftMinVerticalPad: CGFloat = 24
  static let harnessDraftVisualBalanceOffset: CGFloat = 56
  /// 見出しとカードの間隔。
  static let harnessDraftHeadingGap: CGFloat = 16
  /// カード（Usage フッター帯を含む）と溝切替の間隔、溝切替と 1 行案内の間隔。
  static let harnessDraftGrooveTopGap: CGFloat = 14
  static let harnessDraftNoticeTopGap: CGFloat = 12
  /// 溝の角丸・内側の余白・項目の間隔。
  static let harnessDraftGrooveRadius: CGFloat = 9
  static let harnessDraftGroovePad: CGFloat = 3
  static let harnessDraftGrooveItemGap: CGFloat = 2
  /// 項目の角丸・高さ・左右の余白。
  static let harnessDraftGrooveItemRadius: CGFloat = 6
  static let harnessDraftGrooveItemHeight: CGFloat = 26
  static let harnessDraftGrooveItemPadX: CGFloat = 14
  /// `/` 補完を描く最小の高さ（ドラフト・ストリーム共通。これより余白が狭い窓では描かない）。
  static let harnessSlashMinDisplayHeight: CGFloat = 36
  /// バナー右端の閉じるボタンの印の幅（初回接続失敗・一時エラー共通）。
  static let harnessBannerDismissGlyph: CGFloat = 9
}

extension ThemeColors {
  var harnessDraftGrooveBg: Color { Color(nsColor: Theme.Color.harnessDraftGrooveBg) }
  var harnessDraftGrooveInset: Color { Color(nsColor: Theme.Color.harnessDraftGrooveInset) }
  var harnessDraftGrooveActiveBg: Color { Color(nsColor: Theme.Color.harnessDraftGrooveActiveBg) }
  var harnessDraftGrooveActiveHighlight: Color {
    Color(nsColor: Theme.Color.harnessDraftGrooveActiveHighlight)
  }
  var harnessDraftGrooveActiveShadow: Color {
    Color(nsColor: Theme.Color.harnessDraftGrooveActiveShadow)
  }
}

extension ThemeFonts {
  var harnessDraftHeading: Font { Font(Theme.Typography.harnessDraftHeading as CTFont) }
  var harnessDraftGrooveItem: Font { Font(Theme.Typography.harnessDraftGrooveItem as CTFont) }
  var harnessDraftGrooveItemActive: Font {
    Font(Theme.Typography.harnessDraftGrooveItemActive as CTFont)
  }
  var harnessDraftNotice: Font { Font(Theme.Typography.harnessDraftNotice as CTFont) }
}
