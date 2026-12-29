import AppKit

extension Theme.Typography {
  static let editorSyncCount = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
  static let editorCommitPrompt = NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
  static let editorCommitMessage = NSFont.systemFont(ofSize: 12.5, weight: .regular)
}

extension Theme.Layout {
  static let editorBranchGlyph: CGFloat = 12
  static let editorSyncArrowGap: CGFloat = 1
  static let editorCommitRowPad: CGFloat = 8
  static let editorCommitRowPadLeading: CGFloat = 14
  static let editorCommitRowGap: CGFloat = 9
  static let editorCommitMessage: CGFloat = 30
  static let editorCommitMessageLine: CGFloat = 20
  static let editorCommitButtonPadLeading: CGFloat = 12
  static let editorCommitButtonPadTrailing: CGFloat = 10
  static let editorCommitCaretPadX: CGFloat = 7
  static let editorCommitFailureGap: CGFloat = 8
  static let editorCommitFailurePadX: CGFloat = 14
  static let editorCommitFailurePadTop: CGFloat = 9
  static let editorCommitFailurePadBottom: CGFloat = 10
  static let editorCommitFailureGlyphTop: CGFloat = 2
  static let editorCommitMenuGap: CGFloat = 6
  static let editorCommitMenuWidth: CGFloat = 250
  static let editorCommitMenuRadius: CGFloat = 10
}

extension Theme.Opacity {
  static let editorCommitDivider: Double = 0.22
  static let editorCommitNeutralDivider: Double = 0.12
  static let editorCommitNeutral: Double = 0.09
  static let editorCommitFailureGround: Double = 0.1
  static let editorCommitFailureLine: Double = 0.3
}
