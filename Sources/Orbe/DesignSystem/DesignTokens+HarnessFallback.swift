import AppKit
import SwiftUI

extension Theme.Color {
  static let harnessPriorityActionHover = NSColor(name: nil) { ap in
    ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10)
      : NSColor(srgbRed: 0x3a / 255, green: 0x31 / 255, blue: 0x51 / 255, alpha: 0.10)
  }
}

extension Theme.Typography {
  static let harnessPriorityNumber = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessPriorityMetric = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  static let harnessPriorityLeadWidth: CGFloat = 22
  static let harnessPriorityLeadGap: CGFloat = 5
  static let harnessPriorityLiveDot: CGFloat = 4.5
  static let harnessPriorityActionSize: CGFloat = 22
  static let harnessPriorityActionGlyph: CGFloat = 11
  static let harnessPriorityActionGap: CGFloat = 1
}

extension Theme.Opacity {
  static let harnessPriorityActionDisabled: CGFloat = 0.22
}

extension ThemeColors {
  var harnessPriorityActionHover: Color { Color(nsColor: Theme.Color.harnessPriorityActionHover) }
}
