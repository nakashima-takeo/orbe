import AppKit

extension Theme.Typography {
  static let editorDiffHeaderPath = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorDiffHeaderName = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
  static let editorDiffHeaderBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorDiffHeaderLines = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorDiffHeaderBackSha = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
}

extension Theme.Layout {
  static let editorDiffHeader: CGFloat = 36
  static let editorDiffHeaderGap: CGFloat = 8
  static let editorDiffHeaderLeading: CGFloat = 12
  static let editorDiffHeaderLeadingPullRequest: CGFloat = 18
  static let editorDiffHeaderTrailing: CGFloat = 12
  static let editorDiffHeaderFileIcon: CGFloat = 14
  static let editorDiffHeaderDot: CGFloat = 7
  static let editorDiffHeaderBadge: CGFloat = 12
  static let editorDiffHeaderDivider: CGFloat = 16
  static let editorDiffHeaderDividerInset: CGFloat = 6
  static let editorDiffHeaderToggle: CGFloat = 18
  static let editorDiffHeaderToggleRadius: CGFloat = 4
  static let editorDiffHeaderChevron: CGFloat = 14
  static let editorDiffHeaderChevronStroke: CGFloat = 1.4
  static let editorDiffHeaderBackPadX: CGFloat = 6
  static let editorDiffHeaderUnderlineOffset: CGFloat = 2
  static let editorDiffHeaderUnresolvedGlyph: CGFloat = 12
  static let editorDiffHeaderUnresolvedGap: CGFloat = 3
  static let editorDiffHeaderActionGap: CGFloat = 4
  static let editorDiffHeaderActionDividerInset: CGFloat = 3
  static let editorDiffHeaderIconButtonWidth: CGFloat = 24
  static let editorDiffHeaderIconButtonHeight: CGFloat = 22
  static let editorDiffHeaderIconButtonRadius: CGFloat = 5
  static let editorDiffHeaderIconGlyph: CGFloat = 15
  static let editorDiffHeaderProgressBox: CGFloat = 20
  static let editorDiffHeaderProgressTrailing: CGFloat = 2
  static let editorDiffHeaderProgressSize: CGFloat = 16
  static let editorDiffHeaderProgressRadius: CGFloat = 5.5
  static let editorDiffHeaderProgressTrackStroke: CGFloat = 2
  static let editorDiffHeaderProgressFillStroke: CGFloat = 2.2
}

extension Theme.Opacity {
  static let editorDiffHeaderGround: Double = 0.10
  static let editorDiffHeaderLine: Double = 0.14
  static let editorDiffHeaderDivider: Double = 0.15
  static let editorDiffHeaderStagedMix: CGFloat = 0.14
  static let editorDiffHeaderStagedLine: CGFloat = 0.34
  static let editorDiffHeaderButtonHover: CGFloat = 0.10
  static let editorDiffHeaderStageFill: CGFloat = 0.08
  static let editorDiffHeaderStageHover: CGFloat = 0.26
  static let editorDiffHeaderStagedHoverBorder: CGFloat = 0.45
  static let editorDiffHeaderDiscardIcon: CGFloat = 0.72
  static let editorDiffHeaderDiscardHover: CGFloat = 0.16
  static let editorDiffHeaderProgressTrack: CGFloat = 0.18
}

extension Theme.Color {
  static let editorDiffHeaderStagedGround = editorMix(
    bgBase, accentPrimary, ratio: Theme.Opacity.editorDiffHeaderStagedMix)
  static let editorDiffHeaderStagedLine = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStagedLine)
  static let editorDiffHeaderButtonHover = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderButtonHover)
  static let editorDiffHeaderStageFill = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStageFill)
  static let editorDiffHeaderStageHover = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStageHover)
  static let editorDiffHeaderStagedHoverBorder = accentPrimary.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderStagedHoverBorder)
  static let editorDiffHeaderDiscardIcon = editorMuted.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderDiscardIcon)
  static let editorDiffHeaderDiscardHover = danger.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderDiscardHover)
  static let editorDiffHeaderProgressTrack = surfaceInk.withAlphaComponent(
    Theme.Opacity.editorDiffHeaderProgressTrack)
}
