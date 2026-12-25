import AppKit
import SwiftUI

extension Theme.Typography {
  static let harnessDraftHeading = NSFont.systemFont(ofSize: 15.5, weight: .semibold)
  static let harnessDraftNotice = NSFont.systemFont(ofSize: 11.5, weight: .regular)
}

extension Theme.Layout {
  static let harnessDraftMinVerticalPad: CGFloat = 24
  static let harnessDraftVisualBalanceOffset: CGFloat = 56
  static let harnessDraftHeadingGap: CGFloat = 14
  static let harnessDraftNoticeTopGap: CGFloat = 12
  static let harnessSlashMinDisplayHeight: CGFloat = 36
  static let harnessBannerDismissGlyph: CGFloat = 9
}

extension ThemeFonts {
  var harnessDraftHeading: Font { Font(Theme.Typography.harnessDraftHeading as CTFont) }
  var harnessDraftNotice: Font { Font(Theme.Typography.harnessDraftNotice as CTFont) }
}
