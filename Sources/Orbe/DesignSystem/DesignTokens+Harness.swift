import AppKit
import SwiftUI

/// ハーネスストリーム UI のトークン。
extension Theme.Color {
  /// Assistant 本文内のインラインコード・コードブロックと確認カードのコマンド面の淡地。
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
  /// メタ行・ログ補足・作業まとめ行の内訳・diff 行番号の静かな文字色。
  static let harnessTextSubtle = harnessDynAB(
    light: (0x827a98, 1), dark: (0x7d758c, 1))
  /// ユーザー発話カードの電紫 tint 地・極細枠・上端インナーシマー・本文色。
  static let harnessUserSurface = harnessDynAB(
    light: (0x6d43d8, 0.07), dark: (0x9068f0, 0.09))
  static let harnessUserSurfaceBorder = harnessDynAB(
    light: (0x6d43d8, 0.17), dark: (0xb18aff, 0.18))
  static let harnessUserSurfaceHighlight = harnessDynAB(
    light: (0xffffff, 0.75), dark: (0xffffff, 0.05))
  static let harnessUserTextStrong = harnessDynAB(
    light: (0x271e3f, 1), dark: (0xf2eefc, 1))
  /// 浮遊コンポーザーカードの面・通常枠・フォーカス枠・上端インナーシマー・フォーカスハロー・影。
  static let harnessComposerBg = harnessDynAB(
    light: (0xffffff, 0.94), dark: (0x1f1b2c, 0.86))
  static let harnessComposerBorder = harnessDynAB(
    light: (0x6e5aaa, 0.22), dark: (0xc7b9eb, 0.18))
  static let harnessComposerBorderFocus = harnessDynAB(
    light: (0x6d43d8, 0.58), dark: (0x9a76f5, 0.62))
  static let harnessComposerInnerShimmer = harnessDynAB(
    light: (0xffffff, 0.96), dark: (0xffffff, 0.07))
  static let harnessComposerFocusHalo = harnessDynAB(
    light: (0x6d43d8, 0.12), dark: (0x9068f0, 0.14))
  static let harnessComposerShadow = harnessDynAB(
    light: (0x463278, 0.11), dark: (0x000000, 0.42))
  /// 稼働中コンポーザーカードの青発光枠とハロー影。
  static let harnessComposerLiveBorder = harnessDynAB(
    light: (0x1f66c9, 0.54), dark: (0x85adff, 0.56))
  static let harnessComposerLiveHalo = harnessDynAB(
    light: (0x1f66c9, 0.14), dark: (0x85adff, 0.16))
  /// カード上端の一体化ライブキャップの淡青地と、上端 2px ライン上を流れる光流色。
  static let harnessLiveCapBg = harnessDynAB(
    light: (0x1f66c9, 0.085), dark: (0x85adff, 0.095))
  static let harnessLiveCapSheen = harnessDynAB(
    light: (0xffffff, 0.85), dark: (0xffffff, 0.70))
  /// 空入力・待機時の送信ボタンの地と前景色。
  static let harnessSendIdleBg = harnessDynAB(
    light: (0x6d43d8, 0.14), dark: (0x9068f0, 0.20))
  static let harnessSendIdleFg = harnessDynAB(
    light: (0x6d43d8, 1), dark: (0xb996ff, 1))

  /// ハーネストークンの dark / light 動的色（`DesignTokens+HarnessTurnSpine.swift` も共用）。
  static func harnessDynAB(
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
  /// `gpt-5.4 (codex)` 表記の `(cli)` をモデル名の何倍の大きさで添えるか。
  static let harnessModelPairCliScale: CGFloat = 0.92
  /// パンくずバーの日本語ラベル・ヒント（sans 11.5）と現在ノード名（sans 11.5 medium）。
  static let harnessBreadcrumb = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessBreadcrumbCurrent = NSFont.systemFont(ofSize: 11.5, weight: .medium)
  /// 利用者・親依頼の発話本文（sans 13.5 medium、行高 1.56）。
  static let harnessUserBody = NSFont.systemFont(ofSize: 13.5, weight: .medium)
  static let harnessUserBodyLineHeight: CGFloat = 1.56
  /// 発話先頭のプロンプト記号 `❯`（mono 13 semibold）。
  static let harnessUserPrompt = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
  /// 発話先頭の `/skill` タグ（mono 12 medium）。
  static let harnessUserSkill = NSFont.monospacedSystemFont(ofSize: 12, weight: .medium)
  /// Assistant Markdown 本文（sans 13.5 regular / semibold、行高 1.68）。
  static let harnessAssistantBody = NSFont.systemFont(ofSize: 13.5, weight: .regular)
  static let harnessAssistantBodyStrong = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
  static let harnessAssistantBodyLineHeight: CGFloat = 1.68
  /// Assistant 本文内のインラインコード・コードブロック（mono 11.5）。
  static let harnessAssistantCode = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  /// 1 行折りたたみログ（mono 11.5）とインライン操作語（sans 10.5）。
  static let harnessLogRow = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let harnessLogAction = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  /// 作業まとめ行の見出し（完了済 sans 12 medium／実行中 sans 12 semibold）・内訳と要約（sans 11／mono 11）・失敗件数バッジ（sans 10.5 medium）。
  static let harnessWorkSummary = NSFont.systemFont(ofSize: 12, weight: .medium)
  static let harnessWorkSummaryRunning = NSFont.systemFont(ofSize: 12, weight: .semibold)
  static let harnessWorkDetail = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessWorkDetailMono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessWorkBadge = NSFont.systemFont(ofSize: 10.5, weight: .medium)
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
  /// 入力欄・確認カード・`/` 補完のタイポ。
  static let harnessComposerInput = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let harnessInquiryHeader = NSFont.systemFont(ofSize: 12, weight: .semibold)
  static let harnessInquiryBody = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let harnessInquiryOptionLabel = NSFont.systemFont(ofSize: 12, weight: .medium)
  static let harnessInquiryDescription = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessInquirySource = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessInquiryMeta = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let harnessInquiryOtherInput = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessInquiryCommand = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let harnessSlashCommand = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
  /// カード下部ツールバー（日本語ラベルは sans 11、モデル表示・承認ポリシーは mono 11、`Allow all` の強調文字と
  /// 次ターン反映のアンバーピルは mono 11 medium、停止は sans 10.5 medium）。
  static let harnessToolbar = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessToolbarMono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessToolbarBadge = NSFont.systemFont(ofSize: 10.5, weight: .medium)
  static let harnessToolbarPill = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
  /// ライブキャップのフェーズ語・詳細（散文 sans／ツール詳細 mono）・経過秒・並列子チップ。
  static let harnessLivePhase = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let harnessLiveDetailProse = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessLiveDetailCode = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessLiveElapsed = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessLiveChip = NSFont.systemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  /// ストリームカラム最大幅と余白。
  static let harnessStreamMaxWidth: CGFloat = 740
  static let harnessStreamPadX: CGFloat = 24
  static let harnessStreamPadTop: CGFloat = 24
  static let harnessStreamPadBottom: CGFloat = 18
  static let harnessMetaBottomGap: CGFloat = 20
  static let harnessAssistantGapY: CGFloat = 10
  /// ユーザー発話カードとキャンバス直書き本文・完了メタ行の幾何。
  static let harnessUserCardRadius: CGFloat = 10
  static let harnessUserCardPadX: CGFloat = 14
  static let harnessUserCardPadY: CGFloat = 10
  static let harnessStreamBodyInset: CGFloat = 4
  static let harnessTurnTopGap: CGFloat = 28
  static let harnessTurnBottomGap: CGFloat = 14
  static let harnessTurnMetaTopGap: CGFloat = 8
  /// 生成中キャレット（回答末尾の点滅バー）の幾何。
  static let harnessStreamCaretWidth: CGFloat = 1.5
  static let harnessStreamCaretHeight: CGFloat = 14
  static let harnessStreamCaretRadius: CGFloat = 1
  static let harnessStreamCaretLeadingGap: CGFloat = 3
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
  /// 作業まとめ行（完了済の静かな行・実行中の淡青地）とステップツリー・失敗件数バッジの幾何。
  static let harnessWorkGroupGapY: CGFloat = 4
  static let harnessWorkSummaryPadX: CGFloat = 8
  static let harnessWorkSummaryPadY: CGFloat = 4
  static let harnessWorkSummaryRadius: CGFloat = 6
  static let harnessWorkSummaryRunningPadX: CGFloat = 12
  static let harnessWorkSummaryRunningPadY: CGFloat = 6
  static let harnessWorkSummaryRunningRadius: CGFloat = 7
  static let harnessWorkTreeIndent: CGFloat = 5
  static let harnessWorkTreePadLeading: CGFloat = 14
  static let harnessWorkStepVerbWidth: CGFloat = 48
  static let harnessWorkStepDetailIndent: CGFloat = 16
  static let harnessWorkTrailingChevronSize: CGFloat = 8
  static let harnessWorkBadgeRadius: CGFloat = 4
  static let harnessWorkBadgePadX: CGFloat = 6
  static let harnessWorkBadgePadY: CGFloat = 1.5
  /// diff ブロックの幾何。
  static let harnessDiffLineNumberWidth: CGFloat = 32
  static let harnessDiffSignWidth: CGFloat = 14
  static let harnessDiffRowHeight: CGFloat = 18
  /// 共有 Markdown（`.harnessStream`）の寸法。
  static let harnessMarkdownBlockGap: CGFloat = 7
  static let harnessMarkdownListIndent: CGFloat = 18
  static let harnessMarkdownListMarkerGap: CGFloat = 6
  static let harnessMarkdownQuoteBar: CGFloat = 2
  static let harnessMarkdownQuoteGap: CGFloat = 8
  static let harnessMarkdownCodePad: CGFloat = 10
  static let harnessMarkdownCodeRadius: CGFloat = 6
  /// `gpt-5.4 (codex)` 表記のモデル名と `(cli)` の間。
  static let harnessModelPairGap: CGFloat = 5
  /// パンくず・バナー・状態パネル・ボタン。
  static let harnessBreadcrumbPadY: CGFloat = 8
  static let harnessBreadcrumbItemPadX: CGFloat = 5
  static let harnessBreadcrumbItemRadius: CGFloat = 5
  static let harnessBreadcrumbGlyphSize: CGFloat = 10
  static let harnessBannerPadY: CGFloat = 8
  static let harnessStatePanelMaxWidth: CGFloat = 460
  static let harnessButtonHeight: CGFloat = 26
  static let harnessButtonPadX: CGFloat = 11
  static let harnessButtonRadius: CGFloat = 6
  static let harnessScrollBottomPinThreshold: CGFloat = 32
  /// 浮遊コンポーザーカードの幾何。
  static let harnessComposerCardRadius: CGFloat = 12
  static let harnessComposerTopAccentHeight: CGFloat = 2
  static let harnessComposerOuterPadTop: CGFloat = 4
  static let harnessComposerOuterPadBottom: CGFloat = 16
  static let harnessComposerFocusHaloWidth: CGFloat = 2.5
  static let harnessComposerShadowRadius: CGFloat = 16
  static let harnessComposerShadowY: CGFloat = 12
  static let harnessComposerHaloRadius: CGFloat = 12
  static let harnessComposerInputPadTop: CGFloat = 10
  static let harnessComposerInputPadX: CGFloat = 13
  static let harnessComposerInputPadBottom: CGFloat = 4
  static let harnessComposerInputLineHeight: CGFloat = 19
  static let harnessComposerToolbarPadTop: CGFloat = 3
  static let harnessComposerToolbarPadX: CGFloat = 8
  static let harnessComposerToolbarPadBottom: CGFloat = 7
  static let harnessComposerToolbarGap: CGFloat = 3
  static let harnessComposerToolbarButtonHeight: CGFloat = 22
  static let harnessComposerToolbarButtonPadX: CGFloat = 6
  static let harnessComposerToolbarButtonRadius: CGFloat = 5
  static let harnessComposerToolbarPillHeight: CGFloat = 22
  static let harnessComposerToolbarChevronSize: CGFloat = 7
  static let harnessComposerActionButtonSize: CGFloat = 24
  static let harnessComposerActionButtonRadius: CGFloat = 7
  static let harnessComposerSendGlyphSize: CGFloat = 10
  static let harnessComposerStopPadX: CGFloat = 9
  static let harnessComposerStopSquareSize: CGFloat = 6.5
  static let harnessComposerStopSquareRadius: CGFloat = 1.5
  static let harnessComposerQueuedPadX: CGFloat = 14
  static let harnessComposerQueuedPadY: CGFloat = 6
  /// ライブキャップと並列子チップの幾何。
  static let harnessLiveCapPadX: CGFloat = 14
  static let harnessLiveCapPadY: CGFloat = 8
  static let harnessLiveCapGlyphSize: CGFloat = 11
  static let harnessLiveSheenWidthRatio: CGFloat = 0.38
  static let harnessLiveChipHeight: CGFloat = 21
  static let harnessLiveChipRadius: CGFloat = 5
  static let harnessLiveChipPadX: CGFloat = 7
  static let harnessLiveChipGlyphSize: CGFloat = 9
  /// 確認カード（許可・質問）の幾何。
  static let harnessInquiryCardPadX: CGFloat = 15
  static let harnessInquiryCardPadTop: CGFloat = 12
  static let harnessInquiryCardPadBottom: CGFloat = 11
  static let harnessInquiryCardGap: CGFloat = 9
  static let harnessInquiryHeaderGlyphSize: CGFloat = 10
  static let harnessInquiryTabUnderlineHeight: CGFloat = 1.5
  static let harnessInquirySourcePadX: CGFloat = 5
  static let harnessInquiryCmdRadius: CGFloat = 7
  static let harnessInquiryCmdPadX: CGFloat = 10
  static let harnessInquiryCmdPadY: CGFloat = 8
  static let harnessInquiryButtonHeight: CGFloat = 25
  static let harnessInquiryButtonPadX: CGFloat = 11
  static let harnessInquiryFocusRingOffset: CGFloat = 2
  static let harnessInquiryOptionRadius: CGFloat = 7
  static let harnessInquiryOptionPadX: CGFloat = 9
  static let harnessInquiryOptionPadY: CGFloat = 5.5
  static let harnessInquiryOptionNumWidth: CGFloat = 14
  static let harnessInquiryOptionCheckSize: CGFloat = 9
  static let harnessInquiryCheckboxSize: CGFloat = 13
  static let harnessInquiryCheckboxRadius: CGFloat = 3
  static let harnessInquiryQuestionMaxHeight: CGFloat = 140
  static let harnessInquiryOptionsMaxHeight: CGFloat = 200
  static let harnessInquiryMaterialMaxHeight: CGFloat = 220
  static let harnessInquiryOtherLineHeight: CGFloat = 18
  static let harnessInquiryOtherHeight: CGFloat = 26
  static let harnessInquiryGlyphSize: CGFloat = 11
  /// `/` 補完ポップアップの幾何。
  static let harnessSlashMaxHeight: CGFloat = 230
  static let harnessSlashRowPadX: CGFloat = 9
  static let harnessSlashRowPadY: CGFloat = 5
  static let harnessSlashRowRadius: CGFloat = 6
  static let harnessSlashCommandMinWidth: CGFloat = 128
  static let harnessSlashArrowSize: CGFloat = 9
  /// `sessions` パレット行の幾何。
  static let harnessSessionPaletteIndent: CGFloat = 12
  static let harnessSessionPaletteGlyphSize: CGFloat = 11
}

extension Theme.Opacity {
  /// ハーネスのゴーストボタン・第 2 アクション・停止ボタン・完了メタの強弱（`surfaceInk` 等の基色へ乗じる）。
  static let harnessLogRowHover: CGFloat = 0.04
  static let harnessGhostHover: CGFloat = 0.07
  static let harnessGhostOpen: CGFloat = 0.10
  static let harnessButtonSecondary: CGFloat = 0.07
  static let harnessButtonSecondaryHover: CGFloat = 0.10
  static let harnessStopBorder: CGFloat = 0.38
  static let harnessStopHover: CGFloat = 0.24
  static let harnessTurnMeta: CGFloat = 0.85
  static let harnessDangerWarningBorder: CGFloat = 0.36
  static let harnessChipHoverBorder: CGFloat = 0.35
}

extension Theme.Motion {
  /// ライブキャップ上端 2px ラインの光流周期（Reduce Motion・静止プレビュー時は停止）。
  static let harnessLiveSheen: Double = 2.4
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
  var harnessUserSurface: Color { Color(nsColor: Theme.Color.harnessUserSurface) }
  var harnessUserSurfaceBorder: Color { Color(nsColor: Theme.Color.harnessUserSurfaceBorder) }
  var harnessUserSurfaceHighlight: Color {
    Color(nsColor: Theme.Color.harnessUserSurfaceHighlight)
  }
  var harnessUserTextStrong: Color { Color(nsColor: Theme.Color.harnessUserTextStrong) }
  var harnessComposerBg: Color { Color(nsColor: Theme.Color.harnessComposerBg) }
  var harnessComposerBorder: Color { Color(nsColor: Theme.Color.harnessComposerBorder) }
  var harnessComposerBorderFocus: Color { Color(nsColor: Theme.Color.harnessComposerBorderFocus) }
  var harnessComposerInnerShimmer: Color {
    Color(nsColor: Theme.Color.harnessComposerInnerShimmer)
  }
  var harnessComposerFocusHalo: Color { Color(nsColor: Theme.Color.harnessComposerFocusHalo) }
  var harnessComposerShadow: Color { Color(nsColor: Theme.Color.harnessComposerShadow) }
  var harnessComposerLiveBorder: Color { Color(nsColor: Theme.Color.harnessComposerLiveBorder) }
  var harnessComposerLiveHalo: Color { Color(nsColor: Theme.Color.harnessComposerLiveHalo) }
  var harnessLiveCapBg: Color { Color(nsColor: Theme.Color.harnessLiveCapBg) }
  var harnessLiveCapSheen: Color { Color(nsColor: Theme.Color.harnessLiveCapSheen) }
  var harnessSendIdleBg: Color { Color(nsColor: Theme.Color.harnessSendIdleBg) }
  var harnessSendIdleFg: Color { Color(nsColor: Theme.Color.harnessSendIdleFg) }
}

extension ThemeFonts {
  var harnessMeta: Font { Font(Theme.Typography.harnessMeta as CTFont) }
  var harnessBreadcrumb: Font { Font(Theme.Typography.harnessBreadcrumb as CTFont) }
  var harnessBreadcrumbCurrent: Font {
    Font(Theme.Typography.harnessBreadcrumbCurrent as CTFont)
  }
  var harnessUserBody: Font { Font(Theme.Typography.harnessUserBody as CTFont) }
  var harnessUserPrompt: Font { Font(Theme.Typography.harnessUserPrompt as CTFont) }
  var harnessUserSkill: Font { Font(Theme.Typography.harnessUserSkill as CTFont) }
  var harnessWorkSummary: Font { Font(Theme.Typography.harnessWorkSummary as CTFont) }
  var harnessWorkSummaryRunning: Font {
    Font(Theme.Typography.harnessWorkSummaryRunning as CTFont)
  }
  var harnessWorkDetail: Font { Font(Theme.Typography.harnessWorkDetail as CTFont) }
  var harnessWorkDetailMono: Font { Font(Theme.Typography.harnessWorkDetailMono as CTFont) }
  var harnessWorkBadge: Font { Font(Theme.Typography.harnessWorkBadge as CTFont) }
  var harnessLogRow: Font { Font(Theme.Typography.harnessLogRow as CTFont) }
  var harnessLogAction: Font { Font(Theme.Typography.harnessLogAction as CTFont) }
  var harnessLogBodyCode: Font { Font(Theme.Typography.harnessLogBodyCode as CTFont) }
  var harnessLogBodyProse: Font { Font(Theme.Typography.harnessLogBodyProse as CTFont) }
  var harnessDiffSign: Font { Font(Theme.Typography.harnessDiffSign as CTFont) }
  var harnessStateTitle: Font { Font(Theme.Typography.harnessStateTitle as CTFont) }
  var harnessStateBody: Font { Font(Theme.Typography.harnessStateBody as CTFont) }
  var harnessButton: Font { Font(Theme.Typography.harnessButton as CTFont) }
  var harnessButtonPrimary: Font { Font(Theme.Typography.harnessButtonPrimary as CTFont) }
  var harnessInquiryHeader: Font { Font(Theme.Typography.harnessInquiryHeader as CTFont) }
  var harnessInquiryBody: Font { Font(Theme.Typography.harnessInquiryBody as CTFont) }
  var harnessInquiryOptionLabel: Font { Font(Theme.Typography.harnessInquiryOptionLabel as CTFont) }
  var harnessInquiryDescription: Font {
    Font(Theme.Typography.harnessInquiryDescription as CTFont)
  }
  var harnessInquirySource: Font { Font(Theme.Typography.harnessInquirySource as CTFont) }
  var harnessInquiryMeta: Font { Font(Theme.Typography.harnessInquiryMeta as CTFont) }
  var harnessInquiryOtherInput: Font { Font(Theme.Typography.harnessInquiryOtherInput as CTFont) }
  var harnessInquiryCommand: Font { Font(Theme.Typography.harnessInquiryCommand as CTFont) }
  var harnessSlashCommand: Font { Font(Theme.Typography.harnessSlashCommand as CTFont) }
  var harnessToolbar: Font { Font(Theme.Typography.harnessToolbar as CTFont) }
  var harnessToolbarMono: Font { Font(Theme.Typography.harnessToolbarMono as CTFont) }
  var harnessToolbarBadge: Font { Font(Theme.Typography.harnessToolbarBadge as CTFont) }
  var harnessToolbarPill: Font { Font(Theme.Typography.harnessToolbarPill as CTFont) }
  var harnessLivePhase: Font { Font(Theme.Typography.harnessLivePhase as CTFont) }
  var harnessLiveDetailProse: Font { Font(Theme.Typography.harnessLiveDetailProse as CTFont) }
  var harnessLiveDetailCode: Font { Font(Theme.Typography.harnessLiveDetailCode as CTFont) }
  var harnessLiveElapsed: Font { Font(Theme.Typography.harnessLiveElapsed as CTFont) }
  var harnessLiveChip: Font { Font(Theme.Typography.harnessLiveChip as CTFont) }
}
