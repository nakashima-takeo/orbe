import AppKit
import SwiftUI

/// ハーネスのカード直結ポップオーバー 4 種・常時 Usage フッター帯・親 CLI 切替の境界線のトークン。
extension Theme.Color {
  /// Usage のバー（ミニバー・詳細バー）の溝と、通常時の塗り。
  static let harnessUsageBarTrack = harnessPopoverDyn(
    light: (0x3a3151, 0.11), dark: (0xffffff, 0.085))
  static let harnessUsageBarFill = harnessPopoverDyn(
    light: (0x5c5375, 0.48), dark: (0xc7b9eb, 0.44))
  /// 温存トグル（自動選択の対象＝ON の地とノブ、温存中＝OFF の地とノブ）。無彩で控えめに置く。
  static let harnessReserveToggleOnBg = harnessPopoverDyn(
    light: (0x5c5375, 0.30), dark: (0xc7b9eb, 0.24))
  static let harnessReserveToggleOnKnob = harnessPopoverDyn(
    light: (0xffffff, 1), dark: (0xece7f6, 0.90))
  static let harnessReserveToggleOffBg = harnessPopoverDyn(
    light: (0x3a3151, 0.13), dark: (0xffffff, 0.055))
  static let harnessReserveToggleOffKnob = harnessPopoverDyn(
    light: (0xffffff, 0.90), dark: (0x8a8298, 0.62))

  private static func harnessPopoverDyn(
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
  /// ポップオーバーの検索欄・行（sans / mono 12）と行右端の補足（sans 10.5）。
  static let harnessPopoverField = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let harnessPopoverRow = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let harnessPopoverRowMono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let harnessPopoverRowSub = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  /// 行右端の超過枠の要約（mono 10.5）と設定パレット検索ピッカーの操作行の文言（sans 11.5）。
  static let harnessPopoverRowSubMono = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let harnessPopoverRowAction = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  /// CLI 見出し（mono 10 semibold）と見出し右端の使用率（mono 10）。
  static let harnessPopoverSection = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
  static let harnessPopoverSectionMeta = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  /// 利用枠ごとのサブ見出しの枠名（sans 10）。
  static let harnessPopoverPoolLabel = NSFont.systemFont(ofSize: 10, weight: .regular)
  /// 承認ポリシー行の名前（sans 12 medium）。説明は `harnessPopoverRowSub`。
  static let harnessPopoverPolicyTitle = NSFont.systemFont(ofSize: 12, weight: .medium)
  /// セッション一覧ポップオーバーの行名（sans 11.5 regular / 親・現在行 medium）。
  static let harnessPopoverSessionRow = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessPopoverSessionRowStrong = NSFont.systemFont(ofSize: 11.5, weight: .medium)
  /// 詳細 Usage ポップオーバーの節見出し（sans 11 medium）・使用率（mono 11.5）・補足（mono 10.5）。
  static let harnessUsageHeading = NSFont.systemFont(ofSize: 11, weight: .medium)
  static let harnessUsageValue = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let harnessUsageSub = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  /// CLI 名（mono 11 medium）・使用中タグ（sans 9.5）・更新ボタンと取得状態（sans 10.5）・リセット残り（mono 10）。
  static let harnessUsageCliName = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
  static let harnessUsageTag = NSFont.systemFont(ofSize: 9.5, weight: .regular)
  static let harnessUsageWindowLabel = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let harnessUsageReset = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  /// 常時 Usage フッター帯の空表示（sans 11）と、フォルダ・ブランチ・`ctx`・`5h`・`7d`・%（mono 11）。
  static let harnessUsageFooter = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessUsageFooterMono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  /// 親 CLI 切替の境界線の見出し（mono 10.5）と展開要約（sans 11）。
  static let harnessHandoffLabel = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let harnessHandoffDetail = NSFont.systemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  /// 4 種ポップオーバーの共通幾何（角丸・幅・カードとの間隔・内側クランプ・窓端の余白・一覧上限）。
  static let harnessPopoverRadius: CGFloat = 11
  static let harnessPopoverModelWidth: CGFloat = 356
  static let harnessPopoverApprovalWidth: CGFloat = 278
  static let harnessPopoverSessionsWidth: CGFloat = 288
  static let harnessPopoverUsageWidth: CGFloat = 326
  static let harnessPopoverMinWidth: CGFloat = 220
  static let harnessPopoverCardGap: CGFloat = 8
  static let harnessPopoverFooterGap: CGFloat = 6
  static let harnessPopoverCardInset: CGFloat = 10
  static let harnessPopoverUsageInset: CGFloat = 6
  static let harnessPopoverWindowInset: CGFloat = 12
  static let harnessPopoverListMaxHeight: CGFloat = 310
  /// 一覧の内側余白・行・CLI 見出し・チェック印の列。
  static let harnessPopoverListPad: CGFloat = 5
  static let harnessPopoverRowPadX: CGFloat = 8
  static let harnessPopoverRowPadY: CGFloat = 6.5
  static let harnessPopoverRowRadius: CGFloat = 7
  static let harnessPopoverRowGap: CGFloat = 8
  static let harnessPopoverCheckWidth: CGFloat = 12
  static let harnessPopoverCheckGlyph: CGFloat = 11
  /// 設定パレット検索ピッカーの操作行の行頭印。
  static let harnessPopoverActionGlyph: CGFloat = 10.5
  static let harnessPopoverSectionPadTop: CGFloat = 7
  static let harnessPopoverSectionPadBottom: CGFloat = 3
  /// 利用枠ごとのサブ見出し（行頭はチェック印の列の内側へ字下げ）。
  static let harnessPopoverPoolPadLeading: CGFloat = 26
  static let harnessPopoverPoolPadTop: CGFloat = 5
  static let harnessPopoverPoolPadBottom: CGFloat = 2
  static let harnessPopoverSearchPadX: CGFloat = 11
  static let harnessPopoverSearchPadY: CGFloat = 9
  static let harnessPopoverSearchGlyph: CGFloat = 12
  static let harnessPopoverBandPadY: CGFloat = 6
  static let harnessPopoverPolicyPadX: CGFloat = 9
  static let harnessPopoverPolicyPadY: CGFloat = 7.5
  /// セッション一覧ポップオーバー行の縦余白・深さごとの字下げ・状態グリフと枠幅・現在印。
  static let harnessPopoverSessionRowPadY: CGFloat = 5
  static let harnessPopoverSessionIndent: CGFloat = 12
  static let harnessPopoverSessionGlyphSize: CGFloat = 9.5
  static let harnessPopoverSessionGlyphSlotWidth: CGFloat = 10
  static let harnessPopoverSessionCheckSize: CGFloat = 9
  /// 詳細 Usage ポップオーバーの節・バー・枠の 4 列（`5h`/`7d`・バー・使用率・リセット残り）。
  static let harnessUsageSectionPadX: CGFloat = 13
  static let harnessUsageSectionPadY: CGFloat = 11
  static let harnessUsageSectionGap: CGFloat = 8
  static let harnessUsageBarLargeHeight: CGFloat = 5
  static let harnessUsageQuotaBarHeight: CGFloat = 4
  static let harnessUsageQuotaLabelWidth: CGFloat = 24
  static let harnessUsageQuotaPercentWidth: CGFloat = 34
  static let harnessUsageQuotaResetWidth: CGFloat = 58
  static let harnessUsageBlockGap: CGFloat = 5
  static let harnessUsageTagPadX: CGFloat = 5
  static let harnessUsageTagRadius: CGFloat = 4
  static let harnessUsageRefreshGlyph: CGFloat = 10
  /// `CLI 使用量` 見出し右端の歯車（12pt）と、歯車・`更新` の間隔。
  static let harnessUsageSettingsGlyph: CGFloat = 12
  static let harnessUsageHeaderActionGap: CGFloat = 2
  /// 常時 Usage フッター帯（カード直下 6pt・横 6pt・最小高 24pt・左右の間 10pt）。右の消費指標は内側 3.5×7pt・
  /// 角丸 7pt、左の作業場所は内側 3×4pt・印 11.5pt。指標の間は 8pt、指標内は 4.5pt。
  static let harnessUsageFooterTopGap: CGFloat = 6
  static let harnessUsageFooterInset: CGFloat = 6
  static let harnessUsageFooterMinHeight: CGFloat = 24
  static let harnessUsageFooterSideGap: CGFloat = 10
  static let harnessUsageFooterPadX: CGFloat = 7
  static let harnessUsageFooterPadY: CGFloat = 3.5
  static let harnessUsageFooterRadius: CGFloat = 7
  static let harnessUsageFooterLocationPadX: CGFloat = 4
  static let harnessUsageFooterLocationPadY: CGFloat = 3
  static let harnessUsageFooterGlyph: CGFloat = 11.5
  static let harnessUsageFooterItemGap: CGFloat = 4.5
  static let harnessUsageFooterGroupGap: CGFloat = 8
  static let harnessUsageFooterMetricGap: CGFloat = 4.5
  /// 指標を区切る縦線の高さと、モデルポップオーバー見出し右の `5h`・`7d` の間隔。
  static let harnessUsageDividerHeight: CGFloat = 10
  static let harnessUsageInlineGap: CGFloat = 6
  static let harnessUsageRingSize: CGFloat = 11.5
  static let harnessUsageRingStroke: CGFloat = 1.9
  static let harnessUsageMiniBarWidth: CGFloat = 30
  static let harnessUsageMiniBarHeight: CGFloat = 3.5
  /// 温存トグル（24×13pt のカプセル・ノブ 8pt・ノブの左右の余白 3pt）と、左に添える `温存` との間隔。
  static let harnessReserveToggleWidth: CGFloat = 24
  static let harnessReserveToggleHeight: CGFloat = 13
  static let harnessReserveToggleKnob: CGFloat = 8
  static let harnessReserveToggleKnobInset: CGFloat = 3
  static let harnessReserveLabelGap: CGFloat = 7
  /// フッター帯を含むコンポーザー下端の余白。
  static let harnessComposerOuterPadBottomWithFooter: CGFloat = 12
  /// 親 CLI 切替の 1px 境界線（見出しの間隔・カプセル余白・矢印・開閉印・要約の字下げ）。
  static let harnessHandoffGap: CGFloat = 7
  static let harnessHandoffLabelPadX: CGFloat = 7
  static let harnessHandoffLabelPadY: CGFloat = 2
  static let harnessHandoffArrowSize: CGFloat = 8
  static let harnessHandoffChevronSize: CGFloat = 8
  static let harnessHandoffDetailIndent: CGFloat = 12
  static let harnessHandoffDetailPadX: CGFloat = 12
  static let harnessHandoffDetailPadY: CGFloat = 6
}

extension Theme.Opacity {
  /// フッター帯のホバー・開状態、および見出しホバーの地（`surfaceInk` に乗じる）。
  static let harnessUsageFooterHover: CGFloat = 0.04
  static let harnessUsageFooterOpen: CGFloat = 0.07
  /// フッター帯のリセットまでの残り時間（普段は `harnessTextSubtle` をさらに控える）。
  static let harnessUsageFooterReset: CGFloat = 0.85
  /// 状態帯の区切り・行無効の減光。
  static let harnessPopoverRowDisabled: CGFloat = 0.42
  /// 利用枠のしきい値到達・温存で自動選択から外れるモデル行の減光（選択はできる）。
  static let harnessPopoverRowUnavailable: CGFloat = 0.56
  /// 温存中のプールのゲージ群（Usage ポップオーバー）とフッター帯の `5h`・`7d` の減光。
  static let harnessUsageReservedMeters: CGFloat = 0.42
  static let harnessUsageFooterReserved: CGFloat = 0.45
}

extension ThemeColors {
  var harnessUsageBarTrack: Color { Color(nsColor: Theme.Color.harnessUsageBarTrack) }
  var harnessUsageBarFill: Color { Color(nsColor: Theme.Color.harnessUsageBarFill) }
  var harnessReserveToggleOnBg: Color { Color(nsColor: Theme.Color.harnessReserveToggleOnBg) }
  var harnessReserveToggleOnKnob: Color { Color(nsColor: Theme.Color.harnessReserveToggleOnKnob) }
  var harnessReserveToggleOffBg: Color { Color(nsColor: Theme.Color.harnessReserveToggleOffBg) }
  var harnessReserveToggleOffKnob: Color {
    Color(nsColor: Theme.Color.harnessReserveToggleOffKnob)
  }
}

extension ThemeFonts {
  var harnessPopoverField: Font { Font(Theme.Typography.harnessPopoverField as CTFont) }
  var harnessPopoverRow: Font { Font(Theme.Typography.harnessPopoverRow as CTFont) }
  var harnessPopoverRowMono: Font { Font(Theme.Typography.harnessPopoverRowMono as CTFont) }
  var harnessPopoverRowSub: Font { Font(Theme.Typography.harnessPopoverRowSub as CTFont) }
  var harnessPopoverRowSubMono: Font {
    Font(Theme.Typography.harnessPopoverRowSubMono as CTFont)
  }
  var harnessPopoverRowAction: Font { Font(Theme.Typography.harnessPopoverRowAction as CTFont) }
  var harnessPopoverSection: Font { Font(Theme.Typography.harnessPopoverSection as CTFont) }
  var harnessPopoverSectionMeta: Font {
    Font(Theme.Typography.harnessPopoverSectionMeta as CTFont)
  }
  var harnessPopoverPoolLabel: Font { Font(Theme.Typography.harnessPopoverPoolLabel as CTFont) }
  var harnessPopoverPolicyTitle: Font {
    Font(Theme.Typography.harnessPopoverPolicyTitle as CTFont)
  }
  var harnessPopoverSessionRow: Font {
    Font(Theme.Typography.harnessPopoverSessionRow as CTFont)
  }
  var harnessPopoverSessionRowStrong: Font {
    Font(Theme.Typography.harnessPopoverSessionRowStrong as CTFont)
  }
  var harnessUsageHeading: Font { Font(Theme.Typography.harnessUsageHeading as CTFont) }
  var harnessUsageValue: Font { Font(Theme.Typography.harnessUsageValue as CTFont) }
  var harnessUsageSub: Font { Font(Theme.Typography.harnessUsageSub as CTFont) }
  var harnessUsageCliName: Font { Font(Theme.Typography.harnessUsageCliName as CTFont) }
  var harnessUsageTag: Font { Font(Theme.Typography.harnessUsageTag as CTFont) }
  var harnessUsageWindowLabel: Font { Font(Theme.Typography.harnessUsageWindowLabel as CTFont) }
  var harnessUsageReset: Font { Font(Theme.Typography.harnessUsageReset as CTFont) }
  var harnessUsageFooter: Font { Font(Theme.Typography.harnessUsageFooter as CTFont) }
  var harnessUsageFooterMono: Font { Font(Theme.Typography.harnessUsageFooterMono as CTFont) }
  var harnessHandoffLabel: Font { Font(Theme.Typography.harnessHandoffLabel as CTFont) }
  var harnessHandoffDetail: Font { Font(Theme.Typography.harnessHandoffDetail as CTFont) }
}
