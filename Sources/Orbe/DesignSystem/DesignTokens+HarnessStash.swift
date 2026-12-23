import AppKit
import SwiftUI

/// ハーネスの Stash（項目カード・その場編集・追加の行・入力欄の保存ボタン）のトークン。
extension Theme.Color {
  /// 項目カードの枠（通常・ホバー・選択）。
  static let harnessStashCardBorder = harnessDynAB(
    light: (0x6e5aaa, 0.15), dark: (0xc7b9eb, 0.11))
  static let harnessStashCardBorderHover = harnessDynAB(
    light: (0x6d43d8, 0.30), dark: (0xc7b9eb, 0.22))
  static let harnessStashCardBorderSelected = harnessDynAB(
    light: (0x6d43d8, 0.22), dark: (0xb18aff, 0.20))
  /// 入力欄の文を Stash へ移すボタンの面と枠（通常・ホバー）。
  static let harnessStashSaveBg = harnessDynAB(
    light: (0x3a3151, 0.055), dark: (0xffffff, 0.06))
  static let harnessStashSaveBgHover = harnessDynAB(
    light: (0x3a3151, 0.10), dark: (0xffffff, 0.11))
  static let harnessStashSaveBorder = harnessDynAB(
    light: (0x6e5aaa, 0.15), dark: (0xc7b9eb, 0.13))
  static let harnessStashSaveBorderHover = harnessDynAB(
    light: (0x6e5aaa, 0.28), dark: (0xc7b9eb, 0.24))
  /// 項目の送信ボタン（通常）と、削除ボタンのホバーの枠。
  static let harnessStashSendBorder = harnessDynAB(
    light: (0x6d43d8, 0.24), dark: (0xb18aff, 0.26))
  static let harnessStashDeleteBorder = harnessDynAB(
    light: (0xb4144a, 0.28), dark: (0xd16969, 0.34))
  /// 一覧と追加の行の区切り線。
  static let harnessStashDivider = harnessDynAB(
    light: (0x6e5aaa, 0.16), dark: (0xc7b9eb, 0.13))
}

extension Theme.Typography {
  /// 項目の本文と編集欄（sans 12）、先頭の `/<名前>`（mono 11）。
  static let harnessStashBody = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let harnessStashSkill = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessStashBodyLineHeight: CGFloat = 1.54
  /// 編集欄のボタン（sans 11 regular / 主ボタン medium）と、追加の行・0 件の案内（sans 11.5）。
  static let harnessStashButton = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessStashButtonStrong = NSFont.systemFont(ofSize: 11, weight: .medium)
  static let harnessStashRow = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessStashRowLineHeight: CGFloat = 1.55
}

extension Theme.Layout {
  static let harnessPopoverStashWidth: CGFloat = 452
  /// 3 行の項目 2 件と追加の行が収まる器の最小の高さ。
  static let harnessPopoverStashMinHeight: CGFloat = 212
  static let harnessStashListPad: CGFloat = 7
  static let harnessStashListGap: CGFloat = 6
  /// 項目カード（角丸・余白・本文とボタンの間隔・ボタン同士の間隔・本文の最大行数）。
  static let harnessStashCardRadius: CGFloat = 8
  static let harnessStashCardPadY: CGFloat = 9
  static let harnessStashCardPadLeading: CGFloat = 12
  static let harnessStashCardPadTrailing: CGFloat = 10
  static let harnessStashCardGap: CGFloat = 10
  static let harnessStashCardMaxLines = 3
  /// 先頭の `/<名前>` と本文の間を 5pt にするため、間の空白に足す字送り。
  static let harnessStashSkillKerning: CGFloat = 1.6
  static let harnessStashButtonGap: CGFloat = 5
  /// 編集欄（項目の内側の左右余白・欄とボタン列の間隔・欄の最小の高さと最大の行数）。
  static let harnessStashEditorPadX: CGFloat = 11
  static let harnessStashEditorGap: CGFloat = 6
  static let harnessStashEditorMinHeight: CGFloat = 48
  static let harnessStashEditorMaxLines = 10
  /// 編集欄のボタン（高さ・左右余白・角丸・印とラベルの間隔・送信の印の幅と枠の幅）。
  static let harnessStashMiniButtonHeight: CGFloat = 24
  static let harnessStashMiniButtonPadX: CGFloat = 9
  static let harnessStashMiniButtonRadius: CGFloat = 6
  static let harnessStashMiniButtonGap: CGFloat = 4
  static let harnessStashMiniButtonGlyph: CGFloat = 7.5
  static let harnessStashMiniButtonGlyphBox: CGFloat = 11
  /// 追加の行（帯と行の余白・行の角丸・印とラベルの間隔・印の幅）と、0 件の案内の余白。
  static let harnessStashAddBarPadX: CGFloat = 5
  static let harnessStashAddBarPadY: CGFloat = 4
  static let harnessStashAddRowPadX: CGFloat = 8
  static let harnessStashAddRowPadY: CGFloat = 6
  static let harnessStashAddRowRadius: CGFloat = 6
  static let harnessStashAddRowGap: CGFloat = 7
  static let harnessStashAddGlyph: CGFloat = 11
  static let harnessStashEmptyPadX: CGFloat = 12
  static let harnessStashEmptyPadY: CGFloat = 18
  /// ツールバーの Stash の印と、保存ボタン・削除ボタンの印。
  static let harnessStashToolbarGlyph: CGFloat = 13
  static let harnessStashActionGlyph: CGFloat = 13
}

extension Theme.Opacity {
  /// 項目カードの地（通常・ホバー・編集中）と、編集欄のボタンのホバーの地（いずれも `surfaceInk` に乗じる）。
  static let harnessStashCard: CGFloat = 0.032
  static let harnessStashCardHover: CGFloat = 0.048
  static let harnessStashCardEditing: CGFloat = 0.045
  static let harnessStashMiniButtonHover: CGFloat = 0.08
}

extension ThemeColors {
  var harnessStashCardBorder: Color { Color(nsColor: Theme.Color.harnessStashCardBorder) }
  var harnessStashCardBorderHover: Color {
    Color(nsColor: Theme.Color.harnessStashCardBorderHover)
  }
  var harnessStashCardBorderSelected: Color {
    Color(nsColor: Theme.Color.harnessStashCardBorderSelected)
  }
  var harnessStashSaveBg: Color { Color(nsColor: Theme.Color.harnessStashSaveBg) }
  var harnessStashSaveBgHover: Color { Color(nsColor: Theme.Color.harnessStashSaveBgHover) }
  var harnessStashSaveBorder: Color { Color(nsColor: Theme.Color.harnessStashSaveBorder) }
  var harnessStashSaveBorderHover: Color {
    Color(nsColor: Theme.Color.harnessStashSaveBorderHover)
  }
  var harnessStashSendBorder: Color { Color(nsColor: Theme.Color.harnessStashSendBorder) }
  var harnessStashDeleteBorder: Color { Color(nsColor: Theme.Color.harnessStashDeleteBorder) }
  var harnessStashDivider: Color { Color(nsColor: Theme.Color.harnessStashDivider) }
}

extension ThemeFonts {
  var harnessStashBody: Font { Font(Theme.Typography.harnessStashBody as CTFont) }
  var harnessStashSkill: Font { Font(Theme.Typography.harnessStashSkill as CTFont) }
  var harnessStashButton: Font { Font(Theme.Typography.harnessStashButton as CTFont) }
  var harnessStashButtonStrong: Font { Font(Theme.Typography.harnessStashButtonStrong as CTFont) }
  var harnessStashRow: Font { Font(Theme.Typography.harnessStashRow as CTFont) }
}
