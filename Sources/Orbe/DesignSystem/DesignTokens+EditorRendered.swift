import AppKit

/// 整形表示のトークン。ここに無い色と書体は、`DesignTokens.swift` と `DesignTokens+Editor.swift` のものを使う（→ `RenderedPage`）。
extension Theme.Typography {
  /// 本文（sans 14、行高は字の大きさの 1.7 倍）。
  static let editorRenderedBody = NSFont.systemFont(ofSize: 14, weight: .regular)
  static let editorRenderedBodyLineHeight: CGFloat = 1.7
}

extension Theme.Layout {
  /// 本文の幅の上限（広い面では中央に置く）。
  static let editorRenderedMeasure: CGFloat = 820
  /// SVG の絵のまわりの余白。
  static let editorRenderedPicturePad: CGFloat = 24
  /// SVG の透明な所に敷く市松模様の、1 マスの辺。
  static let editorRenderedCheck: CGFloat = 8
}

extension Theme.Color {
  /// SVG の透明な所に敷く市松模様の 2 色（明暗共通）。どちらのマスの上でも黒い線と白い線の両方がコントラスト比 3 以上になる
  /// 範囲で、2 色を最も離してある——近い 2 色では、灰色の線が模様に紛れる。
  static let editorRenderedCheckDark = editorHex(0x5a5a5a)
  static let editorRenderedCheckLight = editorHex(0x949494)
}
