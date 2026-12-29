import AppKit

extension Theme.Typography {
  static let editorBarChip = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorBarChipFilled = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorBarAction = NSFont.systemFont(ofSize: 12, weight: .semibold)
  static let editorBarFind = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  static let editorBarFindCount = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  static let editorBarChip: CGFloat = 26
  static let editorBarChipRadius: CGFloat = 7
  static let editorBarChipPadX: CGFloat = 8
  static let editorBarChipGap: CGFloat = 6
  static let editorBarChipFilledPadX: CGFloat = 9
  static let editorBarChipFilledGap: CGFloat = 7
  static let editorBarChipReadablePrefix = 4
  static let editorBarSeparator: CGFloat = 16
  static let editorBarIconButton: CGFloat = 26
  static let editorBarIconButtonRadius: CGFloat = 7
  static let editorBarIconGlyph: CGFloat = 14
  static let editorBarAction: CGFloat = 26
  static let editorBarActionRadius: CGFloat = 7
  static let editorBarActionGap: CGFloat = 7
  static let editorBarActionPadLeading: CGFloat = 11
  static let editorBarActionPadTrailing: CGFloat = 6
  static let editorBarActionLead: CGFloat = 12
  static let editorBarFind: CGFloat = 26
  static let editorBarFindWidth: CGFloat = 290
  static let editorBarFindMinWidth: CGFloat = 180
  static let editorBarFindCountTrailing: CGFloat = 6
  static let editorBarFailureDot: CGFloat = 6
}

extension Theme.Opacity {
  static let editorBarChipFill: Double = 0.08
  static let editorBarIconPressed: Double = 0.08
  static let editorBarActionFill: Double = 0.24
  static let editorBarActionOpen: Double = 0.36
  static let editorBarActionBorder: Double = 0.6
  static let editorBarSeparator: Double = 0.15
}
