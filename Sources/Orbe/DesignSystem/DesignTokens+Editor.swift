import AppKit
import OrbeEditorCore
import SwiftUI

extension Theme.Color {
  static let editorGhost = editorDyn(light: 0xd9d3e6, dark: 0x3d3752)
  static let editorText = editorDyn(light: 0x4d4368, dark: 0xcdc7e2)
  static let editorTertiary = editorDyn(light: 0xaca4bd, dark: 0x6d667a)
  static let editorMuted = editorPerAppearance(light: editorHex(0x736b89), dark: textMuted)
  static let editorWaiting = editorPerAppearance(light: editorHex(0x8f6400), dark: stateWaiting)
  static let editorWaitingInk = stateWaiting
  static let editorCaution = editorDyn(light: 0xa07f0c, dark: 0xe2cd6d)
  static let editorOnDanger = editorDyn(light: 0xffffff, dark: 0xffffff)
  static let diffAdded = editorDyn(light: 0x0969da, dark: 0x5ea8ff)
  static let diffRemoved = editorDyn(light: 0xbc4c00, dark: 0xf0883e)
  static let diffModified = editorDyn(light: 0x8a6d00, dark: 0xe2cd6d)
  static let editorDiffAddedRow = diffAdded.withAlphaComponent(Theme.Opacity.editorDiffRow)
  static let editorDiffRemovedRow = diffRemoved.withAlphaComponent(Theme.Opacity.editorDiffRow)
  static let editorDiffHatch = editorDynA(
    light: 0x8d85a3, dark: 0x8b8397, alpha: Theme.Opacity.editorDiffHatch)
  static let editorDiffFoldGround = editorBarGroove
  static let editorDiffFoldHover = editorDynAB(light: (0x3a3151, 0.06), dark: (0xffffff, 0.06))
  static let editorDiffFoldLine = Theme.Color.surface1
  static let editorBarGroove = editorDynAB(light: (0x3a3151, 0.05), dark: (0x08060c, 0.32))
  static let editorBarInset = editorDynAB(light: (0x3a3151, 0.14), dark: (0x000000, 0.4))
  static let editorConfirmVeil = editorDynAB(light: (0x3a3151, 0.2), dark: (0x000000, 0.42))
  static let editorLineNumber = editorPerAppearance(
    light: editorMuted.withAlphaComponent(0.8), dark: editorMuted.withAlphaComponent(0.55))
  static let editorWhitespace = editorDynA(light: 0x8d85a3, dark: 0x8b8397, alpha: 0.55)

  static let editorSelection = editorDyn(light: 0xadd6ff, dark: 0x264f78)
  static let editorSelectionInactive = editorDyn(light: 0xe5ebf1, dark: 0x3a3d41)
  static let editorListSelection = editorDynAB(
    light: (OrbePalette.Chrome.accentLight, 0.13), dark: (OrbePalette.Chrome.accentDark, 0.17))
  static let editorSidebarGround = editorDynAB(light: (0x3a3151, 0.05), dark: (0x08060c, 0.32))
  static let editorFindMatch = editorDynA(light: 0xea5c00, dark: 0xea5c00, alpha: 0.33)
  static let editorFindMatchCurrent = editorDyn(light: 0xa8ac94, dark: 0x9e6a03)
  static let editorFindLine = editorDynAB(light: (0xfdff00, 0.2), dark: (0xffffff, 0.043))
  static let editorSelectionOccurrence = editorDynAB(light: (0xadd6ff, 0.5), dark: (0xadd6ff, 0.15))
  static let editorWordOccurrence = editorDynAB(light: (0x575757, 0.25), dark: (0x575757, 0.72))
  static let editorMinimapSlider = editorDynAB(light: (0x646464, 0.2), dark: (0x797979, 0.2))
  static let editorMinimapSliderHover = editorDynAB(light: (0x646464, 0.35), dark: (0x646464, 0.35))
  static let editorMinimapSliderActive = editorDynAB(light: (0x000000, 0.3), dark: (0xbfbfbf, 0.2))
  static let editorScrollbarSlider = editorDynAB(light: (0x646464, 0.4), dark: (0x797979, 0.4))
  static let editorScrollbarSliderHover = editorDynAB(light: (0x646464, 0.7), dark: (0x646464, 0.7))
  static let editorScrollbarSliderActive = editorDynAB(
    light: (0x000000, 0.6), dark: (0xbfbfbf, 0.4))
  static let editorRulerFind = editorDynA(light: 0xd18616, dark: 0xd18616, alpha: 0.49)
  static let editorRulerOccurrence = editorDynA(light: 0xa0a0a0, dark: 0xa0a0a0, alpha: 0.8)
  static let editorScrollShadow = editorDyn(light: 0xdddddd, dark: 0x000000)
  static let editorMinimapShadow = editorDynA(light: 0x000000, dark: 0x000000, alpha: 0.08)

  static let syntaxKeyword = editorDyn(light: 0x2f63c9, dark: 0x569cd6)
  static let syntaxKeywordControl = editorDyn(light: 0xa03a98, dark: 0xc586c0)
  static let syntaxType = editorDyn(light: 0x178a72, dark: 0x4ec9b0)
  static let syntaxFunction = editorDyn(light: 0x7a6c10, dark: 0xdcdcaa)
  static let syntaxString = editorDyn(light: 0xb0562a, dark: 0xce9178)
  static let syntaxComment = editorDyn(light: 0x8d87a0, dark: 0x7a7387)
  static let syntaxVariable = editorDyn(light: 0x2a7bbd, dark: 0x9cdcfe)
  static let syntaxPunctuation = editorDyn(light: 0x4a4658, dark: 0xd4d4d4)

  static let syntaxRoleColors: [SyntaxRole: NSColor] = [
    .keyword: syntaxKeyword,
    .keywordControl: syntaxKeywordControl,
    .type: syntaxType,
    .function: syntaxFunction,
    .string: syntaxString,
    .comment: syntaxComment,
    .variable: syntaxVariable,
    .punctuation: syntaxPunctuation,
  ]

  static func editorPerAppearance(light: NSColor, dark: NSColor) -> NSColor {
    NSColor(name: nil) { ap in
      let color = ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      var resolved = color
      ap.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) ?? color }
      return resolved
    }
  }

  static func editorMix(_ base: NSColor, _ tint: NSColor, ratio: CGFloat) -> NSColor {
    NSColor(name: nil) { ap in
      var baseResolved = base
      var tintResolved = tint
      ap.performAsCurrentDrawingAppearance {
        baseResolved = base.usingColorSpace(.sRGB) ?? base
        tintResolved = tint.usingColorSpace(.sRGB) ?? tint
      }
      let keep = 1 - ratio
      return NSColor(
        srgbRed: baseResolved.redComponent * keep + tintResolved.redComponent * ratio,
        green: baseResolved.greenComponent * keep + tintResolved.greenComponent * ratio,
        blue: baseResolved.blueComponent * keep + tintResolved.blueComponent * ratio,
        alpha: baseResolved.alphaComponent * keep + tintResolved.alphaComponent * ratio)
    }
  }

  private static func editorDyn(light: Int, dark: Int) -> NSColor {
    editorDynA(light: light, dark: dark, alpha: 1)
  }

  private static func editorDynA(light: Int, dark: Int, alpha: CGFloat) -> NSColor {
    editorDynAB(light: (light, alpha), dark: (dark, alpha))
  }

  private static func editorDynAB(light: (Int, CGFloat), dark: (Int, CGFloat)) -> NSColor {
    NSColor(name: nil) { ap in
      let (hex, alpha) = ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
      return editorHex(hex, alpha: alpha)
    }
  }

  static func editorHex(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
    NSColor(
      srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
      blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
  }
}

extension Theme.Typography {
  static let editorEmptyTitle = NSFont.systemFont(ofSize: 14, weight: .medium)
  static let editorEmptyText = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorEmptyButton = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorKeyCap = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorTextButton = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorItemButtonPath = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorItemButtonName = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
  static let editorTag = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let editorItemListHeading = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorItemListCount = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
  static let editorItemListName = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorItemListDirectory = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorItemListBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorItemListAction = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorItemListHint = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorSidebarNote = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorCode = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorLineNumber = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorLineHeight: CGFloat = 18
  static let editorBarSwitch = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorBarCount = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
  static let editorBarHint = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorSidebarTab = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorSidebarTabCount = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
  static let editorTreeRow = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorTreeFolder = NSFont.systemFont(ofSize: 12, weight: .medium)
  static let editorTreeBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorTreeFilter = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorSearchTitle = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
  static let editorSearchField = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorSearchOption = NSFont.systemFont(ofSize: 10, weight: .regular)
  static let editorSearchFile = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorSearchDirectory = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let editorSearchCount = NSFont.systemFont(ofSize: 9.5, weight: .regular)
  static let editorSearchMatch = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorSearchNote = NSFont.systemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  static let editorBar: CGFloat = 36
  static let editorSidebar: CGFloat = 264
  static let editorSidebarTab: CGFloat = 24
  static let editorSidebarTabPadX: CGFloat = 9
  static let editorSidebarTabRadius: CGFloat = 6
  static let editorSidebarTabGap: CGFloat = 2
  static let editorSidebarTabsTop: CGFloat = 8
  static let editorSidebarTabsPadX: CGFloat = 8
  static let editorSidebarTabsBottom: CGFloat = 6
  static let editorSidebarMinWidth: CGFloat = 180
  static let editorSidebarMaxWidth: CGFloat = 480
  static let editorBodyMinWidth: CGFloat = 160
  static let editorSidebarHandle: CGFloat = 7
  static let editorResizeHighlight: CGFloat = 2.5
  static let editorKeyCap: CGFloat = 18
  static let editorKeyCapPadX: CGFloat = 4
  static let editorKeyCapRadius: CGFloat = 5
  static let editorKeyCapGlyph: CGFloat = 12
  static let editorTextButton: CGFloat = 22
  static let editorTextButtonPadX: CGFloat = 7
  static let editorTextButtonRadius: CGFloat = 6
  static let editorTextButtonGlyph: CGFloat = 14
  static let editorTextButtonGap: CGFloat = 5
  static let editorTextButtonKeyGap: CGFloat = 11
  static let editorLargeButton: CGFloat = 30
  static let editorLargeButtonRadius: CGFloat = 8
  static let editorLargeButtonPadX: CGFloat = 14
  static let editorItemButton: CGFloat = 26
  static let editorItemButtonPadX: CGFloat = 8
  static let editorItemButtonRadius: CGFloat = 7
  static let editorItemButtonGap: CGFloat = 6
  static let editorItemButtonCaret: CGFloat = 14
  static let editorItemDot: CGFloat = 7
  static let editorTagPadX: CGFloat = 6
  static let editorTagPadY: CGFloat = 1
  static let editorTagRadius: CGFloat = 4
  static let editorItemListWidth: CGFloat = 420
  static let editorItemListRow: CGFloat = 26
  static let editorItemListPad: CGFloat = 5
  static let editorItemListRowRadius: CGFloat = 6
  static let editorItemListRowPadX: CGFloat = 8
  static let editorItemListRowGap: CGFloat = 8
  static let editorItemListActionPadX: CGFloat = 10
  static let editorItemListMark: CGFloat = 16
  static let editorItemListMarkGlyph: CGFloat = 10
  static let editorItemListBadge: CGFloat = 12
  static let editorItemListFooter: CGFloat = 34
  static let editorItemListHintGap: CGFloat = 14
  static let editorItemListBottom: CGFloat = 12
  static let editorRow: CGFloat = 20
  static let editorTreeTopPad: CGFloat = 8
  static let editorTreeField: CGFloat = 26
  static let editorTreeFieldGap: CGFloat = 4
  static let editorTreeInset: CGFloat = 6
  static let editorTreeRowRadius: CGFloat = 6
  static let editorTreeRowLeading: CGFloat = 4
  static let editorTreeRowTrailing: CGFloat = 8
  static let editorTreeIndent: CGFloat = 12
  static let editorTreeTwistie: CGFloat = 16
  static let editorTreeChevron: CGFloat = 12
  static let editorTreeTwistieGap: CGFloat = 2
  static let editorTreeIconGap: CGFloat = 5
  static let editorTreeDotGap: CGFloat = 8
  static let editorTreeBadge: CGFloat = 12
  static let editorTreeGuideOffset = (editorTreeTwistie - Theme.Stroke.hairline) / 2
  static let editorFileIcon: CGFloat = 13
  static let editorLineNumberGutter: CGFloat = 50
  static let editorMarkGutter: CGFloat = 19
  static let editorScrollbar: CGFloat = 14
  static let editorHorizontalScrollbar: CGFloat = 12
  static let editorSidebarScrollbar: CGFloat = 10
  static let editorMinimapMaxWidth: CGFloat = 120
  static let editorMinimapHiddenWidth: CGFloat = 1080
  static let editorSearchHeader: CGFloat = 38
  static let editorSearchHeaderLeading: CGFloat = 12
  static let editorSearchHeaderTrailing: CGFloat = 8
  static let editorSearchHeaderGap: CGFloat = 6
  static let editorSearchField: CGFloat = 28
  static let editorSearchFieldBottom: CGFloat = 6
  static let editorSearchSummaryTop: CGFloat = 4
  static let editorSearchOption: CGFloat = 20
  static let editorSearchRow: CGFloat = 20
  static let editorSearchMatchIndent: CGFloat = 40
  static let editorSearchCountWidth: CGFloat = 18
  static let editorSearchCountHeight: CGFloat = 16
  static let editorSearchChevron: CGFloat = 10
  static let editorProgressLine: CGFloat = 2
}

extension Theme.Opacity {
  static let editorSunkLight: Double = 0.3
  static let editorFillLight: Double = 0.6
  static let editorHairlineLight: Double = 1.4
  static let editorKeyCap: Double = 0.07
  static let editorTextButtonFill: Double = 0.08
  static let editorTextButtonFillHover: Double = 0.12
  static let editorLargeButtonKeyCap: Double = 0.16
  static let editorItemButtonFill: Double = 0.06
  static let editorItemButtonBorder: Double = 0.05
  static let editorItemButtonOpen: Double = 0.11
  static let editorTag: Double = 0.2
  static let editorItemListHover: Double = 0.045
  static let editorItemListMarkHover: Double = 0.10
  static let editorTreeHover: Double = 0.045
  static let editorTreeGuide: Double = 0.08
  static let editorTreeOpen: Double = 0.06
  static let editorTreeOpenBorder: Double = 0.05
}

extension Theme.Motion {
  static let editorSliderFadeIn: Double = 0.1
  static let editorScrollbarFadeOut: Double = 0.8
  static let editorScrollbarHideDelay: Double = 0.5
}
