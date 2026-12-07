import AppKit
import SwiftUI

/// 持ち主が持つ行の列（`RowList`）を SwiftUI に載せる。読む値は載せる側が model から読んで渡し、値が変わったときだけ
/// 列を更新する。列を載せるのは view の同一性ごとに 1 度だけなので、列を差し替える持ち主は、差し替えるたびに載せる
/// view の同一性も替える。
struct RowListHost<Source: RowListSource>: NSViewRepresentable {
  let list: RowList<Source>
  let rowsVersion: Int
  let selection: Source.Selection?
  /// 選んだ行を見える所へ送る要求の版（nil なら、選択が変わるたびに送る）。
  var revealVersion: Int?
  let emoji: NSFont?
  let wantsFocus: Bool

  func makeNSView(context: Context) -> RowList<Source> { list }

  /// 与えられた大きさを埋める（AppKit の自動レイアウトで測らせない。更新のたびに部分木を測る手間がかかる）。
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: RowList<Source>, context: Context)
    -> CGSize?
  {
    proposal.replacingUnspecifiedDimensions()
  }

  func updateNSView(_ list: RowList<Source>, context: Context) {
    list.update(
      rowsVersion: rowsVersion, selection: selection, revealVersion: revealVersion, emoji: emoji,
      wantsFocus: wantsFocus)
  }
}
