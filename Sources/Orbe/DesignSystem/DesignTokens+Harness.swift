import AppKit
import SwiftUI

/// ハーネスストリーム UI のトークン（`DesignTokens+Browser.swift` と同型）。
extension Theme.Color {
  /// Assistant 本文内のインラインコード・コードブロック・待機プレビューの淡地。
  static let harnessCodeBg = harnessDynAB(
    light: (0x3a3151, 0.055), dark: (0xffffff, 0.048))
  /// diff 追加行の淡地（`diff.added` 基調）。
  static let harnessDiffAddedBg = harnessDynAB(
    light: (0x0969da, 0.09), dark: (0x5ea8ff, 0.10))
  /// diff 削除行の淡地（`diff.removed` 基調）。
  static let harnessDiffRemovedBg = harnessDynAB(
    light: (0xbc4c00, 0.09), dark: (0xf0883e, 0.10))
  /// 展開ログ左端の縦ガイド線・強めの区切り線。
  static let harnessLogGuide = harnessDynAB(
    light: (0x6e5aaa, 0.22), dark: (0xc7b9eb, 0.15))
  /// 接続バナー下端の 1px 線。
  static let harnessBannerBorder = harnessDynAB(
    light: (0x6e5aaa, 0.16), dark: (0xc7b9eb, 0.12))
  /// 上部バナーの淡地（通常・注意・失敗）。
  static let harnessBannerNeutralBg = harnessDynAB(
    light: (0x3a3151, 0.04), dark: (0xffffff, 0.035))
  static let harnessBannerWarningBg = harnessDynAB(
    light: (0xb17b00, 0.08), dark: (0xeec25a, 0.08))
  static let harnessBannerDangerBg = harnessDynAB(
    light: (0xb4144a, 0.09), dark: (0xd16969, 0.11))
  /// メタ行・思考行・ログ補足・diff 行番号の静かな文字色。
  static let harnessTextSubtle = harnessDynAB(
    light: (0x827a98, 1), dark: (0x7d758c, 1))

  private static func harnessDynAB(
    light: (Int, CGFloat), dark: (Int, CGFloat)
  ) -> NSColor {
    NSColor(name: nil) { ap in
      let (hex, alpha) = ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
        green: CGFloat((hex >> 8) & 0xff) / 255,
        blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
    }
  }
}

extension Theme.Typography {
  /// メタ行・ログ補足・diff 省略行（mono 10.5）。
  static let harnessMeta = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  /// パンくずバー（mono 11）。
  static let harnessBreadcrumb = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  /// 利用者・親依頼の発話本文（sans 13.5）。
  static let harnessUserBody = NSFont.systemFont(ofSize: 13.5, weight: .regular)
  /// 発話先頭のプロンプト記号 `❯`（mono 13 semibold）。
  static let harnessUserPrompt = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
  /// 発話先頭の `/skill` タグ（mono 12 medium）。
  static let harnessUserSkill = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
  /// Assistant Markdown 本文（sans 13 regular / semibold、行高 1.64）。
  static let harnessAssistantBody = NSFont.systemFont(ofSize: 13, weight: .regular)
  static let harnessAssistantBodyStrong = NSFont.systemFont(ofSize: 13, weight: .semibold)
  static let harnessAssistantBodyLineHeight: CGFloat = 1.64
  /// Assistant 本文内のインラインコード・コードブロック（mono 11.5）。
  static let harnessAssistantCode = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  /// 思考出力 `✻` 行（mono 11.5）。
  static let harnessThought = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  /// 1 行折りたたみログ（mono 11.5）とインライン操作語（sans 10.5）。
  static let harnessLogRow = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let harnessLogAction = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  /// 展開ログボディ（コード・差分・出力は mono 11、プローズは sans 12）。
  static let harnessLogBodyCode = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessLogBodyProse = NSFont.systemFont(ofSize: 12, weight: .regular)
  /// diff 行の `+` / `-` 記号（mono 11 semibold）。
  static let harnessDiffSign = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
  /// 空状態・接続中・エラーパネルの見出し（sans 14 semibold）と本文（sans 12.5）。
  static let harnessStateTitle = NSFont.systemFont(ofSize: 14, weight: .semibold)
  static let harnessStateBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  /// 状態パネル・バナーのボタン（sans 11.5 regular / semibold）。
  static let harnessButton = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessButtonPrimary = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  /// 入力欄・確認ドック・`/` 補完・1 行ステータス行のタイポ。
  static let harnessComposerInput = NSFont.systemFont(ofSize: 13, weight: .regular)
  static let harnessInquiryHeader = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
  static let harnessInquiryBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let harnessInquiryDescription = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessSlashCommand = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
  static let harnessStatusLine = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
}

extension Theme.Layout {
  /// ストリームカラム最大幅と余白。
  static let harnessStreamMaxWidth: CGFloat = 740
  static let harnessStreamPadX: CGFloat = 24
  static let harnessStreamPadTop: CGFloat = 24
  static let harnessStreamPadBottom: CGFloat = 18
  static let harnessStreamIndent: CGFloat = 20
  static let harnessMetaBottomGap: CGFloat = 20
  static let harnessTurnTopGap: CGFloat = 24
  static let harnessTurnBottomGap: CGFloat = 12
  static let harnessAssistantGapY: CGFloat = 10
  static let harnessThoughtGapY: CGFloat = 4
  /// 1 行ログと展開ボディの幾何。
  static let harnessLogRowPadX: CGFloat = 6
  static let harnessLogRowPadY: CGFloat = 3
  static let harnessLogRowRadius: CGFloat = 5
  static let harnessLogRowGap: CGFloat = 8
  static let harnessLogDotWidth: CGFloat = 12
  static let harnessLogGlyphSize: CGFloat = 10
  static let harnessLogChevronSize: CGFloat = 9
  static let harnessLogVerbMinWidth: CGFloat = 52
  static let harnessLogBodyIndent: CGFloat = 18
  static let harnessLogBodyPadLeading: CGFloat = 12
  static let harnessLogBodyPadY: CGFloat = 4
  /// diff ブロックの幾何。
  static let harnessDiffLineNumberWidth: CGFloat = 32
  static let harnessDiffSignWidth: CGFloat = 14
  static let harnessDiffRowHeight: CGFloat = 18
  /// 共有 Markdown（`.harnessStream`）の寸法。`inlineCodePad` は背景判定契約により常に正値。
  static let harnessMarkdownBlockGap: CGFloat = 7
  static let harnessMarkdownListIndent: CGFloat = 18
  static let harnessMarkdownListMarkerGap: CGFloat = 6
  static let harnessMarkdownQuoteBar: CGFloat = 2
  static let harnessMarkdownQuoteGap: CGFloat = 8
  static let harnessMarkdownCodePad: CGFloat = 10
  static let harnessMarkdownCodeRadius: CGFloat = 6
  static let harnessMarkdownInlineCodePad: CGFloat = 4
  /// パンくず・バナー・状態パネル・ボタン。
  static let harnessBreadcrumbPadTop: CGFloat = 10
  static let harnessBreadcrumbPadBottom: CGFloat = 8
  static let harnessBannerPadY: CGFloat = 8
  static let harnessStatePanelMaxWidth: CGFloat = 460
  static let harnessButtonHeight: CGFloat = 26
  static let harnessButtonPadX: CGFloat = 11
  static let harnessButtonRadius: CGFloat = 6
  static let harnessScrollBottomPinThreshold: CGFloat = 32
  /// 確認・許可ドックの幾何。
  static let harnessInquiryPadTop: CGFloat = 11
  static let harnessInquiryPadBottom: CGFloat = 10
  static let harnessInquiryIndent: CGFloat = 19
  static let harnessInquiryOptionRadius: CGFloat = 6
  static let harnessInquiryOptionPadX: CGFloat = 8
  static let harnessInquiryOptionPadY: CGFloat = 5
  static let harnessInquiryOptionNumWidth: CGFloat = 14
  static let harnessInquiryCheckboxSize: CGFloat = 14
  static let harnessInquiryCheckboxRadius: CGFloat = 3.5
  static let harnessInquiryOptionsMaxHeight: CGFloat = 200
  static let harnessInquiryMaterialMaxHeight: CGFloat = 220
  static let harnessInquiryOtherLineHeight: CGFloat = 18
  static let harnessInquiryOtherHeight: CGFloat = 26
  static let harnessInquiryButtonHeight: CGFloat = 24
  static let harnessInquiryButtonPadX: CGFloat = 10
  static let harnessInquiryGlyphSize: CGFloat = 11
  /// 入力欄・送信待ち帯・停止ボタン・ステータス行の幾何。
  static let harnessComposerPadTop: CGFloat = 9
  static let harnessComposerPadBottom: CGFloat = 12
  static let harnessComposerLineHeight: CGFloat = 22
  static let harnessComposerStatusGapTop: CGFloat = 6
  static let harnessComposerQueuedPadX: CGFloat = 10
  static let harnessComposerQueuedPadY: CGFloat = 6
  static let harnessStopSquareSize: CGFloat = 7
  static let harnessStopSquareRadius: CGFloat = 1.5
  /// `/` 補完ポップアップの幾何。
  static let harnessSlashMaxHeight: CGFloat = 230
  static let harnessSlashRowPadX: CGFloat = 9
  static let harnessSlashRowPadY: CGFloat = 5
  static let harnessSlashRowRadius: CGFloat = 6
  static let harnessSlashCommandMinWidth: CGFloat = 128
  static let harnessSlashArrowSize: CGFloat = 9
  /// `sessions` パレット行の幾何。
  static let harnessSessionPaletteIndent: CGFloat = 14
  static let harnessSessionPaletteGlyphSize: CGFloat = 11
}

extension ThemeColors {
  var harnessCodeBg: Color { Color(nsColor: Theme.Color.harnessCodeBg) }
  var harnessDiffAddedBg: Color { Color(nsColor: Theme.Color.harnessDiffAddedBg) }
  var harnessDiffRemovedBg: Color { Color(nsColor: Theme.Color.harnessDiffRemovedBg) }
  var harnessLogGuide: Color { Color(nsColor: Theme.Color.harnessLogGuide) }
  var harnessBannerBorder: Color { Color(nsColor: Theme.Color.harnessBannerBorder) }
  var harnessBannerNeutralBg: Color { Color(nsColor: Theme.Color.harnessBannerNeutralBg) }
  var harnessBannerWarningBg: Color { Color(nsColor: Theme.Color.harnessBannerWarningBg) }
  var harnessBannerDangerBg: Color { Color(nsColor: Theme.Color.harnessBannerDangerBg) }
  var harnessTextSubtle: Color { Color(nsColor: Theme.Color.harnessTextSubtle) }
}

extension ThemeFonts {
  var harnessMeta: Font { Font(Theme.Typography.harnessMeta as CTFont) }
  var harnessBreadcrumb: Font { Font(Theme.Typography.harnessBreadcrumb as CTFont) }
  var harnessUserBody: Font { Font(Theme.Typography.harnessUserBody as CTFont) }
  var harnessUserPrompt: Font { Font(Theme.Typography.harnessUserPrompt as CTFont) }
  var harnessUserSkill: Font { Font(Theme.Typography.harnessUserSkill as CTFont) }
  var harnessAssistantBody: Font { Font(Theme.Typography.harnessAssistantBody as CTFont) }
  var harnessAssistantCode: Font { Font(Theme.Typography.harnessAssistantCode as CTFont) }
  var harnessThought: Font { Font(Theme.Typography.harnessThought as CTFont) }
  var harnessLogRow: Font { Font(Theme.Typography.harnessLogRow as CTFont) }
  var harnessLogAction: Font { Font(Theme.Typography.harnessLogAction as CTFont) }
  var harnessLogBodyCode: Font { Font(Theme.Typography.harnessLogBodyCode as CTFont) }
  var harnessLogBodyProse: Font { Font(Theme.Typography.harnessLogBodyProse as CTFont) }
  var harnessDiffSign: Font { Font(Theme.Typography.harnessDiffSign as CTFont) }
  var harnessStateTitle: Font { Font(Theme.Typography.harnessStateTitle as CTFont) }
  var harnessStateBody: Font { Font(Theme.Typography.harnessStateBody as CTFont) }
  var harnessButton: Font { Font(Theme.Typography.harnessButton as CTFont) }
  var harnessButtonPrimary: Font { Font(Theme.Typography.harnessButtonPrimary as CTFont) }
  var harnessComposerInput: Font { Font(Theme.Typography.harnessComposerInput as CTFont) }
  var harnessInquiryHeader: Font { Font(Theme.Typography.harnessInquiryHeader as CTFont) }
  var harnessInquiryBody: Font { Font(Theme.Typography.harnessInquiryBody as CTFont) }
  var harnessInquiryDescription: Font {
    Font(Theme.Typography.harnessInquiryDescription as CTFont)
  }
  var harnessSlashCommand: Font { Font(Theme.Typography.harnessSlashCommand as CTFont) }
  var harnessStatusLine: Font { Font(Theme.Typography.harnessStatusLine as CTFont) }
}
