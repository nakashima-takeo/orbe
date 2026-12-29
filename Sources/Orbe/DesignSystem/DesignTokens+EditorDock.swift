import AppKit

extension Theme.Typography {
  static let editorDockCard = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let editorDockCardLineHeight: CGFloat = 1.55
  static let editorRunningProgress = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  static let editorDockTop: CGFloat = 6
  static let editorDockTrailing: CGFloat = 12
  static let editorDockGap: CGFloat = 6
  static let editorDockWidth: CGFloat = 620
  static let editorDockBottom: CGFloat = 12
  static let editorPopupWidth: CGFloat = 520
  static let editorPopupRadius: CGFloat = 14
  static let editorPopupTintHeight: CGFloat = 132
  static let editorPopupGlow: CGFloat = 22
  static let editorCardRadius: CGFloat = 10
  static let editorCardMinHeight: CGFloat = 34
  static let editorCardPadX: CGFloat = 14
  static let editorCardPadY: CGFloat = 8
  static let editorCardClose: CGFloat = 20
  static let editorCardCloseGlyph: CGFloat = 10
  static let editorCardCloseRadius: CGFloat = 4
  static let editorCardClosePad: CGFloat = 7
  static let editorRunningPadLeading: CGFloat = 14
  static let editorRunningPadTrailing: CGFloat = 6
  static let editorRunningGap: CGFloat = 10
  static let editorRunningProgressWidth: CGFloat = 420
}

extension Theme.Opacity {
  static let editorPopupTintBorder: Double = 0.5
  static let editorPopupTintTop: Double = 0.17
  static let editorPopupTintGlow: Double = 0.13
  static let editorFailureBorder: Double = 0.5
  static let editorCardCloseHover: Double = 0.10
}
