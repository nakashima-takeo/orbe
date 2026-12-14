import SwiftUI

/// 差分の操作ガターと見出し右端のステージ系グリフ（viewBox 16、線幅 1.8、`round` cap / join）。
extension EditorGlyphs {
  /// ステージ: ＋（`M8 3.5v9M3.5 8h9`）。
  static let stagePlus = Glyph(viewBox: 16, stroke: 1.8, rounded: true) { k in
    var path = Path()
    path.move(to: CGPoint(x: 8 * k, y: 3.5 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 12.5 * k))
    path.move(to: CGPoint(x: 3.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 12.5 * k, y: 8 * k))
    return [(path, 1)]
  }

  /// ステージ解除: −（`M3.5 8h9`）。
  static let stageMinus = Glyph(viewBox: 16, stroke: 1.8, rounded: true) { k in
    var path = Path()
    path.move(to: CGPoint(x: 3.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 12.5 * k, y: 8 * k))
    return [(path, 1)]
  }

  /// ステージ済み: チェック（`m3.5 8.5 3 3 6-7`）。
  static let stageCheck = Glyph(viewBox: 16, stroke: 1.8, rounded: true) { k in
    var path = Path()
    path.move(to: CGPoint(x: 3.5 * k, y: 8.5 * k))
    path.addLine(to: CGPoint(x: 6.5 * k, y: 11.5 * k))
    path.addLine(to: CGPoint(x: 12.5 * k, y: 4.5 * k))
    return [(path, 1)]
  }

  /// 変更を破棄: 戻る矢印（`M4 6h5.5a3 3 0 0 1 0 6H6M4 6l2.5-2.5M4 6l2.5 2.5`）。
  static let stageDiscard = Glyph(viewBox: 16, stroke: 1.8, rounded: true) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(4, 6))
    path.addLine(to: p(9.5, 6))
    path.addArc(
      center: p(9.5, 9), radius: 3 * k, startAngle: .degrees(-90), endAngle: .degrees(90),
      clockwise: false)
    path.addLine(to: p(6, 12))
    path.move(to: p(6.5, 3.5))
    path.addLine(to: p(4, 6))
    path.addLine(to: p(6.5, 8.5))
    return [(path, 1)]
  }

  /// ファイルを開く: 四角から右上へ抜ける矢印（`M9 3h4v4M13 3 7.5 8.5M11 9.5V13H3V5h3.5`）。
  static let stageOpenExternal = Glyph(viewBox: 16, stroke: 1.8, rounded: true) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(9, 3))
    path.addLine(to: p(13, 3))
    path.addLine(to: p(13, 7))
    path.move(to: p(13, 3))
    path.addLine(to: p(7.5, 8.5))
    path.move(to: p(11, 9.5))
    path.addLine(to: p(11, 13))
    path.addLine(to: p(3, 13))
    path.addLine(to: p(3, 5))
    path.addLine(to: p(6.5, 5))
    return [(path, 1)]
  }
}
