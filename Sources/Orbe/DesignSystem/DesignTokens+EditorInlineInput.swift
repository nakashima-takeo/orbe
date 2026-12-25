import AppKit

/// ツリーの行内入力の枠のトークン。線は `accent.primary`、地は `bg.base`。
extension Theme.Layout {
  static let editorInlineInput: CGFloat = 18
  static let editorInlineInputRadius: CGFloat = 4
  static let editorInlineInputStroke: CGFloat = 1
  /// 枠の内側の、字の左右の余白。
  static let editorInlineInputPadX: CGFloat = 4
  /// 枠の右端と、git の状態の字の列の間。
  static let editorInlineInputBadgeGap: CGFloat = 2
}
