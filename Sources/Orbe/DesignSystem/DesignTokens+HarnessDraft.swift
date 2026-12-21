import AppKit
import SwiftUI

/// ハーネスの 0 ターン目ドラフト画面（中央見出し・異常時の 1 行案内）のトークンと、
/// ドラフト・ストリーム共通の `/` 補完の最小高、初回接続失敗・一時エラー共通のバナーの閉じる印。
extension Theme.Typography {
  /// 中央見出し「新しい会話」（sans 15.5 semibold）。
  static let harnessDraftHeading = NSFont.systemFont(ofSize: 15.5, weight: .semibold)
  /// フッター帯の下の異常時 1 行案内（sans 11.5）。
  static let harnessDraftNotice = NSFont.systemFont(ofSize: 11.5, weight: .regular)
}

extension Theme.Layout {
  /// 画面上下の最小余白と、視覚的な中心をやや上へ寄せる下側の余白の上限。
  static let harnessDraftMinVerticalPad: CGFloat = 24
  static let harnessDraftVisualBalanceOffset: CGFloat = 56
  /// 見出しとカードの間隔。
  static let harnessDraftHeadingGap: CGFloat = 14
  /// フッター帯と異常時 1 行案内の間隔。
  static let harnessDraftNoticeTopGap: CGFloat = 12
  /// `/` 補完を描く最小の高さ（ドラフト・ストリーム共通。これより余白が狭い窓では描かない）。
  static let harnessSlashMinDisplayHeight: CGFloat = 36
  /// バナー右端の閉じるボタンの印の幅（初回接続失敗・一時エラー共通）。
  static let harnessBannerDismissGlyph: CGFloat = 9
}

extension ThemeFonts {
  var harnessDraftHeading: Font { Font(Theme.Typography.harnessDraftHeading as CTFont) }
  var harnessDraftNotice: Font { Font(Theme.Typography.harnessDraftNotice as CTFont) }
}
