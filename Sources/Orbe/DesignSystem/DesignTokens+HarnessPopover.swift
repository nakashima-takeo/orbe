import AppKit
import SwiftUI

extension Theme.Color {
  static let harnessUsageBarTrack = harnessPopoverDyn(
    light: (0x3a3151, 0.11), dark: (0xffffff, 0.085))
  static let harnessUsageBarFill = harnessPopoverDyn(
    light: (0x5c5375, 0.48), dark: (0xc7b9eb, 0.44))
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
  static let harnessPopoverField = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let harnessPopoverRow = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let harnessPopoverRowMono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let harnessPopoverRowSub = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let harnessPickerCrumbMono = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
  static let harnessPopoverRowSubMono = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let harnessPopoverRowAction = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessPopoverSection = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
  static let harnessPopoverSectionMeta = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let harnessPopoverPoolLabel = NSFont.systemFont(ofSize: 10, weight: .regular)
  static let harnessPopoverPolicyTitle = NSFont.systemFont(ofSize: 12, weight: .medium)
  static let harnessPopoverSessionRow = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let harnessPopoverSessionRowStrong = NSFont.systemFont(ofSize: 11.5, weight: .medium)
  static let harnessUsageHeading = NSFont.systemFont(ofSize: 11, weight: .medium)
  static let harnessUsageValue = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let harnessUsageSub = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let harnessUsageCliName = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
  static let harnessUsageTag = NSFont.systemFont(ofSize: 9.5, weight: .regular)
  static let harnessUsageWindowLabel = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let harnessUsageReset = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let harnessUsageFooter = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessUsageFooterMono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessHandoffLabel = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let harnessHandoffDetail = NSFont.systemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  static let harnessPopoverRadius: CGFloat = 11
  static let harnessPopoverModelWidth: CGFloat = 356
  static let harnessPopoverEffortWidth: CGFloat = 220
  static let harnessPopoverEffortDetailWidth: CGFloat = 356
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
  static let harnessPopoverListPad: CGFloat = 5
  static let harnessPopoverRowPadX: CGFloat = 8
  static let harnessPopoverRowPadY: CGFloat = 6.5
  static let harnessPopoverRowRadius: CGFloat = 7
  static let harnessPopoverRowGap: CGFloat = 8
  static let harnessPopoverCheckWidth: CGFloat = 12
  static let harnessPopoverCheckGlyph: CGFloat = 11
  static let harnessPopoverActionGlyph: CGFloat = 10.5
  static let harnessEffortRowLineHeight: CGFloat = 15
  static let harnessEffortArrowGlyph: CGFloat = 9
  static let harnessEffortArrowGap: CGFloat = 5
  static let harnessEffortBackGlyph: CGFloat = 10
  static let harnessEffortHeadingPadX: CGFloat = 13
  static let harnessEffortHeadingPadBottom: CGFloat = 1
  static let harnessPopoverSectionPadTop: CGFloat = 7
  static let harnessPopoverSectionPadBottom: CGFloat = 3
  static let harnessPopoverPoolPadLeading: CGFloat = 26
  static let harnessPopoverPoolPadTop: CGFloat = 5
  static let harnessPopoverPoolPadBottom: CGFloat = 2
  static let harnessPopoverSearchPadX: CGFloat = 11
  static let harnessPopoverSearchPadY: CGFloat = 9
  static let harnessPopoverSearchGlyph: CGFloat = 12
  static let harnessPopoverBandPadY: CGFloat = 6
  static let harnessPopoverPolicyPadX: CGFloat = 9
  static let harnessPopoverPolicyPadY: CGFloat = 7.5
  static let harnessPopoverSessionRowPadY: CGFloat = 5
  static let harnessPopoverSessionIndent: CGFloat = 12
  static let harnessPopoverSessionGlyphSize: CGFloat = 9.5
  static let harnessPopoverSessionGlyphSlotWidth: CGFloat = 10
  static let harnessPopoverSessionCheckSize: CGFloat = 9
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
  static let harnessUsageSettingsGlyph: CGFloat = 12
  static let harnessUsageHeaderActionGap: CGFloat = 2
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
  static let harnessUsageDividerHeight: CGFloat = 10
  static let harnessUsageInlineGap: CGFloat = 6
  static let harnessUsageRingSize: CGFloat = 11.5
  static let harnessUsageRingStroke: CGFloat = 1.9
  static let harnessUsageMiniBarWidth: CGFloat = 30
  static let harnessUsageMiniBarHeight: CGFloat = 3.5
  static let harnessReserveToggleWidth: CGFloat = 24
  static let harnessReserveToggleHeight: CGFloat = 13
  static let harnessReserveToggleKnob: CGFloat = 8
  static let harnessReserveToggleKnobInset: CGFloat = 3
  static let harnessReserveLabelGap: CGFloat = 7
  static let harnessComposerOuterPadBottomWithFooter: CGFloat = 12
  static let harnessHandoffGap: CGFloat = 21
  static let harnessHandoffLabelPadX: CGFloat = 7
  static let harnessHandoffLabelPadY: CGFloat = 2
  static let harnessHandoffArrowSize: CGFloat = 8
  static let harnessHandoffChevronSize: CGFloat = 8
  static let harnessHandoffDetailIndent: CGFloat = 12
  static let harnessHandoffDetailPadX: CGFloat = 12
  static let harnessHandoffDetailPadY: CGFloat = 6
}

extension Theme.Opacity {
  static let harnessUsageFooterHover: CGFloat = 0.04
  static let harnessUsageFooterOpen: CGFloat = 0.07
  static let harnessUsageFooterReset: CGFloat = 0.85
  static let harnessPopoverRowDisabled: CGFloat = 0.42
  static let harnessPopoverRowUnavailable: CGFloat = 0.56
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
}
