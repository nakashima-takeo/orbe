import AppKit

extension Theme.Typography {
  static let editorCommitListTitle = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorCommitListTitleActive = NSFont.systemFont(ofSize: 12.5, weight: .medium)
  static let editorCommitListMeta = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
  static let editorCommitListRef = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let editorCommitListFile = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorCommitListDirectory = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorCommitListBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorCommitListNote = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorCommitListMore = NSFont.systemFont(ofSize: 11.5, weight: .regular)

  static let editorCommitOverviewMeta = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorCommitOverviewLines = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorCommitOverviewAvatar = NSFont.systemFont(ofSize: 9, weight: .semibold)
  static let editorCommitOverviewTitle = NSFont.systemFont(ofSize: 19, weight: .semibold)
  static let editorCommitOverviewTitleLineHeight: CGFloat = 1.3
  static let editorCommitOverviewTitleTracking: CGFloat = -0.19
  static let editorCommitOverviewBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorCommitOverviewBodyLineHeight: CGFloat = 1.6
  static let editorCommitOverviewMergeNote = NSFont.systemFont(ofSize: 11.5, weight: .regular)
  static let editorCommitOverviewMergeSha = NSFont.monospacedSystemFont(
    ofSize: 11.5, weight: .regular)
  static let editorCommitOverviewStateTitle = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
  static let editorCommitOverviewStateBody = NSFont.systemFont(ofSize: 12.5, weight: .regular)
  static let editorCommitOverviewStateBodyLineHeight: CGFloat = 1.5
}

extension Theme.Layout {
  static let editorCommitListInset: CGFloat = 6
  static let editorCommitListRowHeight: CGFloat = 44
  static let editorCommitListRowWithRefsHeight: CGFloat = 63
  static let editorCommitListChildRow: CGFloat = 20
  static let editorCommitListMoreRow: CGFloat = 24
  static let editorCommitListGuide: CGFloat = 14
  static let editorCommitListColumnPad: CGFloat = 4
  static let editorCommitListTrailingPad: CGFloat = 8
  static let editorCommitListDot: CGFloat = 8
  static let editorCommitListDotTop: CGFloat = 9
  static let editorCommitListDotStroke: CGFloat = 1.5
  static let editorCommitListTitleTop: CGFloat = 5
  static let editorCommitListMetaGap: CGFloat = 1
  static let editorCommitListRefTop: CGFloat = 3
  static let editorCommitListRefHeight: CGFloat = 16
  static let editorCommitListRefPadX: CGFloat = 6
  static let editorCommitListRefRadius: CGFloat = 4
  static let editorCommitListRefGlyph: CGFloat = 10
  static let editorCommitListRefGlyphGap: CGFloat = 4
  static let editorCommitListRefGap: CGFloat = 4
  static let editorCommitListFileGap: CGFloat = 6
  static let editorCommitListFileBadge: CGFloat = 12
  static let editorCommitListNoteLeadingOffset: CGFloat = 6

  static let editorCommitOverviewMaxWidth: CGFloat = 940
  static let editorCommitOverviewTop: CGFloat = 16
  static let editorCommitOverviewTrailing: CGFloat = 24
  static let editorCommitOverviewBottom: CGFloat = 14
  static let editorCommitOverviewLeading: CGFloat = 22
  static let editorCommitOverviewMetaHeight: CGFloat = 20
  static let editorCommitOverviewMetaGap: CGFloat = 8
  static let editorCommitOverviewShaPadX: CGFloat = 7
  static let editorCommitOverviewShaRadius: CGFloat = 5
  static let editorCommitOverviewAvatar: CGFloat = 16
  static let editorCommitOverviewAvatarGap: CGFloat = 6
  static let editorCommitOverviewLinesGap: CGFloat = 6
  static let editorCommitOverviewTitleTop: CGFloat = 8
  static let editorCommitOverviewBodyTop: CGFloat = 6
  static let editorCommitOverviewMergeNoteTop: CGFloat = 10
  static let editorCommitOverviewMergeNotePadY: CGFloat = 5
  static let editorCommitOverviewMergeNotePadX: CGFloat = 10
  static let editorCommitOverviewMergeNoteRadius: CGFloat = 7
  static let editorCommitOverviewStateTop: CGFloat = 10
  static let editorCommitOverviewStateMaxWidth: CGFloat = 560
  static let editorCommitOverviewStatePadY: CGFloat = 20
  static let editorCommitOverviewStatePadX: CGFloat = 22
  static let editorCommitOverviewStateRadius: CGFloat = 10
  static let editorCommitOverviewStateGap: CGFloat = 4
  static let editorCommitOverviewStateButtonTop: CGFloat = 10
  static let editorCommitOverviewStateGlyph: CGFloat = 12
}

extension Theme.Opacity {
  static let editorCommitListLine: Double = 0.15
  static let editorCommitListRowHover: Double = 0.045
  static let editorCommitListLocalRefGround: Double = 0.20
  static let editorCommitListRemoteRefGround: Double = 0.08

  static let editorCommitOverviewShaGround: Double = 0.07
  static let editorCommitOverviewMergeNoteGround: Double = 0.05
  static let editorCommitOverviewStateGround: Double = 0.035
}

extension Theme.Color {
  static let editorCommitOverviewCardBorder = editorPerAppearance(
    light: borderInk.withAlphaComponent(0.14), dark: borderInk.withAlphaComponent(0.08))
}
