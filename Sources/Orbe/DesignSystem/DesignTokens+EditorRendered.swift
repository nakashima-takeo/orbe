import AppKit

/// 整形表示の書体と寸法。色とコードの書体はエディター面のものを使う（→ `RenderedPage`）。
extension Theme.Typography {
  /// 本文（sans 14、行高は字の大きさの 1.7 倍）。
  static let editorRenderedBody = NSFont.systemFont(ofSize: 14, weight: .regular)
  static let editorRenderedBodyLineHeight: CGFloat = 1.7
}

extension Theme.Layout {
  /// 本文の幅の上限（広い面では中央に置く）。
  static let editorRenderedMeasure: CGFloat = 820
}
