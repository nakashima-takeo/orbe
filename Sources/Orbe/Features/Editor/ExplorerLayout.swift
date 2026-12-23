import Foundation

/// エクスプローラーの行の並びの、左の列の host の座標での位置。点から行と、連なりの行の段を引く。行の高さがどれも
/// `editorRow` であることに依る。
struct ExplorerLayout {
  /// 連なりの行の、見えている段。
  struct Segment: Equatable {
    /// 連なりの中の番号。
    let index: Int
    /// 横の範囲（後ろの `/` を含む。頭が省かれていれば、最初の段は「…」を含む）。
    let span: Range<CGFloat>
  }

  /// 一覧の見えている枠。
  var viewport = CGRect.zero
  /// 行の並びの上端（一覧を送ると動く）。
  var contentTop: CGFloat = 0
  /// 連なりの行（`FileTree.Row.id`）ごとの段。
  var segments: [String: [Segment]] = [:]

  /// 点の高さにある行の番号（行の無い高さでは、範囲の外の番号）。一覧の外なら nil。
  func row(at point: CGPoint) -> Int? {
    guard viewport.contains(point) else { return nil }
    return Int(((point.y - contentTop) / Theme.Layout.editorRow).rounded(.down))
  }

  /// フォルダの行 `row` の、横の位置 `x` にあるフォルダのパス。名前の外は、いちばん深いフォルダ。
  func folder(of row: FileTree.Row, atX x: CGFloat) -> String {
    guard let deepest = row.chain.last else { return row.id }
    let segment = segments[row.id]?.first { $0.span.contains(x) }
    return segment.flatMap { row.chain.indices.contains($0.index) ? row.chain[$0.index] : nil }
      ?? deepest
  }
}
