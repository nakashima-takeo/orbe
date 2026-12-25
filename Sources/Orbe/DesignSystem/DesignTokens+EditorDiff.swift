import AppKit
import OrbeEditorCore

extension Theme.Typography {
  static let editorDiffFold = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorDiffNotice = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorDiffNoticeLineHeight: CGFloat = 1.5
  static let editorDiffStepTitle = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
  static let editorDiffStepSubtitle = NSFont.systemFont(ofSize: 10.5, weight: .regular)
  static let editorDiffStepTrailing = NSFont.systemFont(ofSize: 10, weight: .regular)
  static let editorDiffSelectionBanner = NSFont.systemFont(ofSize: 11.5, weight: .medium)
  static let editorDiffSelectionBannerPrimary = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
}

extension Theme.Layout {
  static let editorDiffNumber: CGFloat = 44
  static let editorDiffNumberTrailingInline: CGFloat = 6
  static let editorDiffNumberTrailingSide: CGFloat = 8
  static let editorDiffSign: CGFloat = 18
  static let editorDiffHatchLine: CGFloat = 1
  static let editorDiffHatchSpacing: CGFloat = 6
  static let editorDiffSideWidth: CGFloat = 1000
  static let editorDiffDividerHandle: CGFloat = 9
  static let editorDiffFold: CGFloat = 22
  static let editorDiffFoldLeading: CGFloat = 22
  static let editorDiffFoldGlyph: CGFloat = 14
  static let editorDiffFoldGlyphStroke: CGFloat = 1.4
  static let editorDiffFoldLabelInset: CGFloat = 13
  static let editorDiffNoticePadY: CGFloat = 16
  static let editorDiffNoticePadX: CGFloat = 18
  static let editorDiffEstimate: CGFloat = 240
  static let editorDiffStepCap: CGFloat = 20
  static let editorDiffStepBar: CGFloat = 3
  static let editorDiffStepLeading: CGFloat = 16
  static let editorDiffStepTrailing: CGFloat = 12
  static let editorDiffStepGlyph: CGFloat = 12
  static let editorDiffStepGlyphStroke: CGFloat = 1.8
  static let editorDiffStepGlyphGap: CGFloat = 6
  static let editorDiffStepSubtitleGap: CGFloat = 8
  static let editorDiffStepDashOn: CGFloat = 3
  static let editorDiffStepDashOff: CGFloat = 3
  static let editorDiffActionGutter: CGFloat = 52
  static let editorDiffGutterButtonWidth: CGFloat = 20
  static let editorDiffGutterButtonHeight: CGFloat = 18
  static let editorDiffGutterButtonGap: CGFloat = 4
  static let editorDiffGutterButtonRadius: CGFloat = 4
  static let editorDiffGutterIcon: CGFloat = 14
  static let editorDiffSelectionBanner: CGFloat = 32
  static let editorDiffSelectionBannerPadX: CGFloat = 14
  static let editorDiffSelectionBannerGap: CGFloat = 8
}

extension Theme.Opacity {
  static let editorDiffRow: CGFloat = 0.12
  static let editorDiffCharacter: CGFloat = 0.20
  static let editorDiffInlineCharacter: CGFloat = 0.30
  static let editorDiffHatch: CGFloat = 0.3
  static let editorDiffDivider: Double = 0.07
  static let editorDiffStepStagedGroundLight: CGFloat = 0.065
  static let editorDiffStepStagedGroundDark: CGFloat = 0.075
  static let editorDiffStepStagedCapLight: CGFloat = 0.12
  static let editorDiffStepStagedCapDark: CGFloat = 0.13
  static let editorDiffStepStagedLine: CGFloat = 0.26
  static let editorDiffStepStagedRow: CGFloat = 0.10
  static let editorDiffStepUnstagedCap: CGFloat = 0.035
  static let editorDiffStepUnstagedBar: CGFloat = 0.22
  static let editorDiffStagedHunk: CGFloat = 0.024
  static let editorDiffGutterStagedFill: CGFloat = 0.14
  static let editorDiffGutterSelectedFill: CGFloat = 0.22
  static let editorDiffGutterAccentLine: CGFloat = 0.28
  static let editorDiffGutterResizeHighlight: CGFloat = 0.55
  static let editorDiffGutterStageFill: CGFloat = 0.09
  static let editorDiffGutterStageBorder: CGFloat = 0.08
  static let editorDiffGutterDiscardIcon: CGFloat = 0.72
  static let editorDiffGutterDiscardHover: CGFloat = 0.16
  static let editorDiffGutterUnstageHoverMix: CGFloat = 0.28
  static let editorDiffGutterUnstageHoverBorder: CGFloat = 0.55
  static let editorDiffNumberSelectHover: CGFloat = 0.14
  static let editorDiffSelectedRowOverlay: CGFloat = 0.16
  static let editorDiffSelectionBannerMix: CGFloat = 0.18
  static let editorDiffSelectionBannerLine: CGFloat = 0.45
}

extension Theme.Color {
  static let editorDiffAddedCharacter = diffAdded.withAlphaComponent(
    Theme.Opacity.editorDiffCharacter)
  static let editorDiffRemovedCharacter = diffRemoved.withAlphaComponent(
    Theme.Opacity.editorDiffCharacter)
  static let editorDiffInlineAddedCharacter = diffAdded.withAlphaComponent(
    Theme.Opacity.editorDiffInlineCharacter)
  static let editorDiffInlineRemovedCharacter = diffRemoved.withAlphaComponent(
    Theme.Opacity.editorDiffInlineCharacter)
  static let editorDiffCharacterComment = editorPerAppearance(
    light: editorHex(0x6e6782), dark: editorHex(0xa49fad))
  static let editorDiffCharacterType = editorPerAppearance(
    light: editorHex(0x157b66), dark: syntaxType)
  static let editorDiffCharacterString = editorPerAppearance(
    light: editorHex(0xac5429), dark: syntaxString)
  static let editorDiffCharacterVariable = editorPerAppearance(
    light: editorHex(0x2671ae), dark: syntaxVariable)
  static let editorDiffCharacterRoles: [SyntaxRole: NSColor] = [
    .comment: editorDiffCharacterComment, .type: editorDiffCharacterType,
    .string: editorDiffCharacterString, .variable: editorDiffCharacterVariable,
  ]
  static let editorDiffStepStagedGround = editorPerAppearance(
    light: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedGroundLight),
    dark: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedGroundDark))
  static let editorDiffStepStagedCapGround = editorPerAppearance(
    light: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedCapLight),
    dark: accentPrimary.withAlphaComponent(Theme.Opacity.editorDiffStepStagedCapDark))
  static let editorDiffStepStagedLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffStepStagedLine)
  static let editorDiffStepStagedAddedRow = diffAdded.withAlphaComponent(
    Theme.Opacity.editorDiffStepStagedRow)
  static let editorDiffStepStagedRemovedRow = diffRemoved.withAlphaComponent(
    Theme.Opacity.editorDiffStepStagedRow)
  static let editorDiffStepUnstagedCapGround = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffStepUnstagedCap)
  static let editorDiffStepUnstagedBar = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffStepUnstagedBar)
  static let editorDiffStepBlockBottomLine = editorPerAppearance(
    light: borderInk.withAlphaComponent(
      Theme.Opacity.editorDiffHeaderLine * Theme.Opacity.editorHairlineLight),
    dark: borderInk.withAlphaComponent(Theme.Opacity.editorDiffHeaderLine))
  static let editorDiffStagedHunkGround = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffStagedHunk)
  static let editorDiffGutterLine = surface1
  static let editorDiffGutterResizeHighlight = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterResizeHighlight)
  static let editorDiffGutterStagedFill = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterStagedFill)
  static let editorDiffGutterSelectedFill = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterSelectedFill)
  static let editorDiffGutterAccentLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterAccentLine)
  static let editorDiffGutterStageFill = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffGutterStageFill)
  static let editorDiffGutterStageBorder = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffGutterStageBorder)
  static let editorDiffGutterDiscardIcon = editorMuted.withAlphaComponent(
    Theme.Opacity.editorDiffGutterDiscardIcon)
  static let editorDiffGutterDiscardHover = danger.withAlphaComponent(
    Theme.Opacity.editorDiffGutterDiscardHover)
  static let editorDiffGutterUnstageHover = editorMix(
    bgBase, accentPrimary, ratio: Theme.Opacity.editorDiffGutterUnstageHoverMix)
  static let editorDiffGutterUnstageHoverBorder = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffGutterUnstageHoverBorder)
  static let editorDiffNumberSelectHover = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffNumberSelectHover)
  static let editorDiffSelectedRowOverlay = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffSelectedRowOverlay)
  static let editorDiffSelectedNumberBackground = accentPrimary
  static let editorDiffSelectedNumberText = onAccent
  static let editorDiffSelectionBannerGround = editorMix(
    bgBase, accentPrimary, ratio: Theme.Opacity.editorDiffSelectionBannerMix)
  static let editorDiffSelectionBannerLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffSelectionBannerLine)
}
