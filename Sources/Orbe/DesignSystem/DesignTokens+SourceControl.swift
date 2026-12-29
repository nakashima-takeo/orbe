import AppKit

extension Theme.Typography {
  static let editorScmSection = NSFont.systemFont(ofSize: 11, weight: .semibold)
  static let editorScmCount = NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold)
  static let editorScmFile = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorScmDirectory = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorScmPath = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorScmBadge = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold)
  static let editorScmNote = NSFont.systemFont(ofSize: 11, weight: .regular)
  static let editorScmBand = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
  static let editorScmBandCount = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let editorScmUnpushedHeading = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
  static let editorScmUnpushedHeadingTracking: CGFloat = 0.6
  static let editorScmUnpushedTitle = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorScmUnpushedSha = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
}

extension Theme.Layout {
  static let editorScmGlyph: CGFloat = 13
  static let editorScmTool: CGFloat = 20
  static let editorScmToolGap: CGFloat = 1
  static let editorScmListInset: CGFloat = 6
  static let editorScmAllGap: CGFloat = 3
  static let editorScmAllGlyph: CGFloat = 14
  static let editorScmSectionHead: CGFloat = 22
  static let editorScmSectionGap: CGFloat = 1
  static let editorScmSectionSpace: CGFloat = 7
  static let editorScmSectionLeading: CGFloat = 8
  static let editorScmSectionTrailing: CGFloat = 4
  static let editorScmCountMin: CGFloat = 17
  static let editorScmCountHeight: CGFloat = 15
  static let editorScmCountPadX: CGFloat = 5
  static let editorScmSectionNameGap: CGFloat = 6
  static let editorScmBulkWidth: CGFloat = 21
  static let editorScmBulkHeight: CGFloat = 20
  static let editorScmBulkGlyph: CGFloat = 15
  static let editorScmFilePadX: CGFloat = 8
  static let editorScmFileGap: CGFloat = 6
  static let editorScmRowButton: CGFloat = 20
  static let editorScmRowGlyph: CGFloat = 14
  static let editorScmRowButtonGap: CGFloat = 2
  static let editorScmBadgeGap: CGFloat = 4
  static let editorScmBadge: CGFloat = 12
  static let editorScmNote: CGFloat = 25
  static let editorScmNoteTop: CGFloat = 5
  static let editorScmNoteLeading: CGFloat = 14
  static let editorScmBand: CGFloat = 30
  static let editorScmBandLeading: CGFloat = 14
  static let editorScmBandTrailing: CGFloat = 12
  static let editorScmBandGap: CGFloat = 8
  static let editorScmBandGlyph: CGFloat = 12
  static let editorScmUnpushedPadTop: CGFloat = 10
  static let editorScmUnpushedPadX: CGFloat = 12
  static let editorScmUnpushedPadBottom: CGFloat = 12
  static let editorScmUnpushedHeadingBottom: CGFloat = 4
  static let editorScmUnpushedRow: CGFloat = 22
  static let editorScmUnpushedRowPadX: CGFloat = 4
  static let editorScmUnpushedRowRadius: CGFloat = 5
  static let editorScmUnpushedDot: CGFloat = 7
  static let editorScmUnpushedRowGap: CGFloat = 8
  static let editorScmUnpushedMaxVisibleRows = 4
}

extension Theme.Opacity {
  static let editorScmUnpushedRowHover: Double = 0.06
}
