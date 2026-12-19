import AppKit
import SwiftUI

/// 設定パレットのフォールバック優先順の行（番号・起動先の印・評価結果・ホバー操作）のトークン。
extension Theme.Color {
  /// ホバー操作（上へ・下へ）のホバー地。削除のホバー地は `tintRed`。
  static let harnessPriorityActionHover = NSColor(name: nil) { ap in
    ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10)
      : NSColor(srgbRed: 0x3a / 255, green: 0x31 / 255, blue: 0x51 / 255, alpha: 0.10)
  }
}

extension Theme.Typography {
  /// 優先順の番号と、行右端の評価結果（mono 11）。
  static let harnessPriorityNumber = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  static let harnessPriorityMetric = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
}

extension Theme.Layout {
  /// 行頭（起動先の印 4.5pt と番号）の幅 22pt・印と番号の間 5pt。
  static let harnessPriorityLeadWidth: CGFloat = 22
  static let harnessPriorityLeadGap: CGFloat = 5
  static let harnessPriorityLiveDot: CGFloat = 4.5
  /// ホバー操作のボタン（22×22pt・印 11pt・間 1pt）。
  static let harnessPriorityActionSize: CGFloat = 22
  static let harnessPriorityActionGlyph: CGFloat = 11
  static let harnessPriorityActionGap: CGFloat = 1
}

extension Theme.Opacity {
  /// 先頭の `上へ`・末尾の `下へ` など、押せないホバー操作。
  static let harnessPriorityActionDisabled: CGFloat = 0.22
}

extension ThemeColors {
  var harnessPriorityActionHover: Color { Color(nsColor: Theme.Color.harnessPriorityActionHover) }
}
