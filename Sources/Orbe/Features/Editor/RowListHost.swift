import AppKit
import SwiftUI

struct RowListHost<Source: RowListSource>: NSViewRepresentable {
  let list: RowList<Source>
  let rowsVersion: Int
  let selection: Source.Selection?
  var revealVersion: Int?
  let emoji: NSFont?
  let wantsFocus: Bool

  func makeNSView(context: Context) -> RowList<Source> { list }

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
