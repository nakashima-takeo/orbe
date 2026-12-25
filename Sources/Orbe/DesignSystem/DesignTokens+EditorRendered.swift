import AppKit

extension Theme.Typography {
  static let editorRenderedBody = NSFont.systemFont(ofSize: 14, weight: .regular)
  static let editorRenderedBodyLineHeight: CGFloat = 1.7
}

extension Theme.Layout {
  static let editorRenderedMeasure: CGFloat = 820
  static let editorRenderedPicturePad: CGFloat = 24
  static let editorRenderedCheck: CGFloat = 8
}

extension Theme.Color {
  static let editorRenderedCheckDark = editorHex(0x5a5a5a)
  static let editorRenderedCheckLight = editorHex(0x949494)
}
