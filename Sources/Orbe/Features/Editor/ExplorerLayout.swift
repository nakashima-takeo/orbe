import Foundation

/// エクスプローラーの行の並びの、左の列の host の座標での位置。点から行と、連なりの行の段を引く。
struct ExplorerLayout {
  /// 連なりの行の、見えている段。
  struct Segment: Equatable {
    /// 連なりの中の番号。
    let index: Int
    /// 横の範囲（後ろの `/` を含む。頭が省かれていれば、最初の段は「…」を含む）。
    let span: Range<CGFloat>
  }

  var rows = SidebarRows(rowHeight: Theme.Layout.editorRow)
  /// 連なりの行（`FileTree.Row.id`）ごとの段。
  var segments: [String: [Segment]] = [:]

  /// フォルダの行 `row` の、横の位置 `x` にあるフォルダのパス。名前の外は、いちばん深いフォルダ。
  func folder(of row: FileTree.Row, atX x: CGFloat) -> String {
    guard let deepest = row.chain.last else { return row.id }
    let segment = segments[row.id]?.first { $0.span.contains(x) }
    return segment.flatMap { row.chain.indices.contains($0.index) ? row.chain[$0.index] : nil }
      ?? deepest
  }
}
