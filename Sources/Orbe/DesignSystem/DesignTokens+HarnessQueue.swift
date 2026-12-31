import AppKit
import SwiftUI

extension Theme.Typography {
  static let harnessQueueButton = NSFont.systemFont(ofSize: 10.5, weight: .medium)
}

extension Theme.Layout {
  static let harnessPopoverQueueWidth: CGFloat = 452
  static let harnessQueueListPad: CGFloat = 6
  static let harnessQueueRowHeight: CGFloat = 30
  static let harnessQueueRowPadLeading: CGFloat = 8
  static let harnessQueueRowPadTrailing: CGFloat = 4
  static let harnessQueueNumberWidth: CGFloat = 14
  static let harnessQueueButtonHeight: CGFloat = 22
  static let harnessQueueButtonRadius: CGFloat = 5
  static let harnessQueueButtonGap: CGFloat = 5
  static let harnessQueueButtonPadX: CGFloat = 7
  static let harnessQueueMoreButtonPadX: CGFloat = 6
  static let harnessQueueReturnGlyph: CGFloat = 11
  static let harnessQueueMoreGlyph: CGFloat = 8
  static let harnessQueueMoreGlyphStroke: CGFloat = 1.6
}

extension ThemeFonts {
  var harnessQueueButton: Font { Font(Theme.Typography.harnessQueueButton as CTFont) }
}
