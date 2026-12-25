import AppKit
import SwiftUI

extension Theme.Color {
  static let harnessMdInlineCodeBg = harnessDynAB(
    light: (0x6d43d8, 0.11), dark: (0x9068f0, 0.12))
  static let harnessMdInlineCodeBorder = harnessDynAB(
    light: (0x6d43d8, 0.18), dark: (0xb18aff, 0.20))
  static let harnessMdCodeBlockBg = harnessDynAB(
    light: (0x3a3151, 0.042), dark: (0x0a080e, 0.42))
  static let harnessMdCodeBlockBorder = harnessDynAB(
    light: (0x6e5aaa, 0.14), dark: (0xc7b9eb, 0.10))
  static let harnessMdCodeHeaderBg = harnessDynAB(
    light: (0x3a3151, 0.032), dark: (0xffffff, 0.025))
  static let harnessMdTableHeadBg = harnessDynAB(
    light: (0x3a3151, 0.045), dark: (0xffffff, 0.04))
  static let harnessMdTableRowHover = harnessDynAB(
    light: (0x3a3151, 0.024), dark: (0xffffff, 0.022))
  static let harnessMdQuoteBar = harnessDynAB(
    light: (0x6e5aaa, 0.34), dark: (0xc7b9eb, 0.28))
  static let harnessMdQuoteBg = harnessDynAB(
    light: (0x3a3151, 0.036), dark: (0xffffff, 0.028))
  static let harnessMdLinkUnderline = harnessDynAB(
    light: (0x6d43d8, 0.36), dark: (0xb18aff, 0.40))
  static let harnessMdCheckEmptyBg = harnessDynAB(
    light: (0x3a3151, 0.03), dark: (0xffffff, 0.03))
  static let harnessMdCheckEmptyBorder = harnessDynAB(
    light: (0x6e5aaa, 0.30), dark: (0xc7b9eb, 0.28))
}

extension Theme.Typography {
  static let harnessMdBody = NSFont.systemFont(ofSize: 14, weight: .regular)
  static let harnessMdBodyStrong = NSFont.systemFont(ofSize: 14, weight: .semibold)
  static let harnessMdBodyLineHeight: CGFloat = 1.68
  static let harnessMdH1 = NSFont.systemFont(ofSize: 19, weight: .semibold)
  static let harnessMdH2 = NSFont.systemFont(ofSize: 16.5, weight: .semibold)
  static let harnessMdH3 = NSFont.systemFont(ofSize: 14.5, weight: .semibold)
  static let harnessMdH4 = NSFont.systemFont(ofSize: 14, weight: .semibold)
  static let harnessMdH5 = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
  static let harnessMdH6 = NSFont.systemFont(ofSize: 13, weight: .semibold)
  static let harnessMdHeadingLineHeight: CGFloat = 1.35
  static let harnessMdHeadingTrackingEm: CGFloat = -0.01
  static let harnessMdInlineCode = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
  static let harnessMdCode = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
  static let harnessMdCodeLineHeight: CGFloat = 1.54
  static let harnessMdCodeHeader = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let harnessMdCopyButton = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let harnessMdTable = NSFont.systemFont(ofSize: 13, weight: .regular)
  static let harnessMdTableHeader = NSFont.systemFont(ofSize: 13, weight: .semibold)
  static let harnessMdTableLineHeight: CGFloat = 1.52
  static let harnessMdListNumber = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
}

extension Theme.Layout {
  static let harnessMdH1Top: CGFloat = 28
  static let harnessMdH1Bottom: CGFloat = 11
  static let harnessMdH1RulePadBottom: CGFloat = 6
  static let harnessMdH2Top: CGFloat = 26
  static let harnessMdH2Bottom: CGFloat = 9
  static let harnessMdH2RulePadBottom: CGFloat = 5
  static let harnessMdH3Top: CGFloat = 18
  static let harnessMdH3Bottom: CGFloat = 7
  static let harnessMdH4Top: CGFloat = 14
  static let harnessMdH4Bottom: CGFloat = 5
  static let harnessMdH5Top: CGFloat = 12
  static let harnessMdH5Bottom: CGFloat = 4
  static let harnessMdH6Top: CGFloat = 12
  static let harnessMdH6Bottom: CGFloat = 4
  static let harnessMdHeadingAdjacentTop: CGFloat = 10
  static let harnessMdParaBottom: CGFloat = 14
  static let harnessMdBlockTop: CGFloat = 12
  static let harnessMdBlockBottom: CGFloat = 14
  static let harnessMdHrGap: CGFloat = 22
  static let harnessMdInlineCodePadX: CGFloat = 3.5
  static let harnessMdInlineCodePadY: CGFloat = 1.5
  static let harnessMdInlineCodeRadius: CGFloat = 4.5
  static let harnessMdInlineCodeOuterGap: CGFloat = 2.0
  static let harnessMdLinkUnderlineOffset: CGFloat = 2.5
  static let harnessMdCodeBlockRadius: CGFloat = 8
  static let harnessMdCodeHeaderHeight: CGFloat = 28
  static let harnessMdCodeHeaderPadLeading: CGFloat = 13
  static let harnessMdCodeHeaderPadTrailing: CGFloat = 8
  static let harnessMdCodePadY: CGFloat = 12
  static let harnessMdCodePadX: CGFloat = 14
  static let harnessMdCopyGlyphSize: CGFloat = 12
  static let harnessMdCopyButtonGap: CGFloat = 5
  static let harnessMdCopyButtonPadX: CGFloat = 7
  static let harnessMdCopyButtonPadY: CGFloat = 3
  static let harnessMdCopyButtonRadius: CGFloat = 5
  static let harnessMdCopyFloatingInset: CGFloat = 7
  static let harnessMdTableRadius: CGFloat = 8
  static let harnessMdTableCellPadY: CGFloat = 8
  static let harnessMdTableCellPadX: CGFloat = 12
  static let harnessMdTableColMinFloor: CGFloat = 84
  static let harnessMdTableHeaderCapWidth: CGFloat = 160
  static let harnessMdTableScrollColMax: CGFloat = 280
  static let harnessMdListTightGap: CGFloat = 6
  static let harnessMdListLooseGap: CGFloat = 12
  static let harnessMdNestedListTop: CGFloat = 6
  static let harnessMdNestedListBottom: CGFloat = 2
  static let harnessMdBulletLeadWidth: CGFloat = 14
  static let harnessMdBulletGap: CGFloat = 10
  static let harnessMdBulletSize: CGFloat = 4.5
  static let harnessMdBulletRingStroke: CGFloat = 1.2
  static let harnessMdBulletSquareSize: CGFloat = 4
  static let harnessMdBulletSquareRadius: CGFloat = 1
  static let harnessMdOrderedMinLeadWidth: CGFloat = 22
  static let harnessMdOrderedGap: CGFloat = 8
  static let harnessMdTaskBoxSize: CGFloat = 14
  static let harnessMdTaskBoxRadius: CGFloat = 3.5
  static let harnessMdTaskCheckSize: CGFloat = 9
  static let harnessMdTaskGap: CGFloat = 10
  static let harnessMdQuoteBarWidth: CGFloat = 2.5
  static let harnessMdQuoteRadius: CGFloat = 6
  static let harnessMdQuotePadY: CGFloat = 10
  static let harnessMdQuotePadX: CGFloat = 14
  static let harnessMdFallbackViewportWidth: CGFloat =
    harnessStreamMaxWidth - (harnessStreamPadX + harnessStreamBodyInset) * 2
}

extension ThemeColors {
  var harnessMdInlineCodeBg: Color { Color(nsColor: Theme.Color.harnessMdInlineCodeBg) }
  var harnessMdInlineCodeBorder: Color { Color(nsColor: Theme.Color.harnessMdInlineCodeBorder) }
  var harnessMdCodeBlockBg: Color { Color(nsColor: Theme.Color.harnessMdCodeBlockBg) }
  var harnessMdCodeBlockBorder: Color { Color(nsColor: Theme.Color.harnessMdCodeBlockBorder) }
  var harnessMdCodeHeaderBg: Color { Color(nsColor: Theme.Color.harnessMdCodeHeaderBg) }
  var harnessMdTableHeadBg: Color { Color(nsColor: Theme.Color.harnessMdTableHeadBg) }
  var harnessMdTableRowHover: Color { Color(nsColor: Theme.Color.harnessMdTableRowHover) }
  var harnessMdQuoteBar: Color { Color(nsColor: Theme.Color.harnessMdQuoteBar) }
  var harnessMdQuoteBg: Color { Color(nsColor: Theme.Color.harnessMdQuoteBg) }
  var harnessMdLinkUnderline: Color { Color(nsColor: Theme.Color.harnessMdLinkUnderline) }
  var harnessMdCheckEmptyBg: Color { Color(nsColor: Theme.Color.harnessMdCheckEmptyBg) }
  var harnessMdCheckEmptyBorder: Color { Color(nsColor: Theme.Color.harnessMdCheckEmptyBorder) }
}
