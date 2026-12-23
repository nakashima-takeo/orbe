import Foundation

/// 高さの揃った行の並びの、左の列の host の座標での位置。右クリックの点から行を引く。
struct SidebarRows {
  let rowHeight: CGFloat
  /// 一覧の見えている枠。
  var viewport = CGRect.zero
  /// 行の並びの上端（一覧をスクロールすると動く）。
  var contentTop: CGFloat = 0

  /// 点の高さにある行の番号（行の無い高さでは、範囲の外の番号）。一覧の外なら nil。
  func index(at point: CGPoint) -> Int? {
    guard viewport.contains(point) else { return nil }
    return Int(((point.y - contentTop) / rowHeight).rounded(.down))
  }
}
