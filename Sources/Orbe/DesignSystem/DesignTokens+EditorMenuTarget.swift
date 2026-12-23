import AppKit

/// 右クリックのメニューの対象（行と、連なりの段）に付ける枠のトークン。色は `accent.primary`。
extension Theme.Layout {
  /// 枠の線の太さ。
  static let editorMenuTargetStroke: CGFloat = 1.5
  /// 段の枠と地の角丸。
  static let editorMenuTargetSegmentRadius: CGFloat = 4
}

extension Theme.Opacity {
  /// 段の地（`accent.primary` の α）。
  static let editorMenuTargetSegment: Double = 0.22
}
