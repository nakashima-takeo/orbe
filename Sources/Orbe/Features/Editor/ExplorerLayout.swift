import Foundation

struct ExplorerLayout {
  struct Segment: Equatable {
    let index: Int
    let span: Range<CGFloat>
  }

  var rows = SidebarRows(rowHeight: Theme.Layout.editorRow)
  var segments: [String: [Segment]] = [:]

  func folder(of row: FileTree.Row, atX x: CGFloat) -> String {
    guard let deepest = row.chain.last else { return row.id }
    let segment = segments[row.id]?.first { $0.span.contains(x) }
    return segment.flatMap { row.chain.indices.contains($0.index) ? row.chain[$0.index] : nil }
      ?? deepest
  }
}
