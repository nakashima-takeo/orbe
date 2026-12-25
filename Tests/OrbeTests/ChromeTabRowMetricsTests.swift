import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class ChromeTabRowMetricsTests: OrbeTestCase {

  private let contentWidth: CGFloat = 100

  private func fittingSize<V: View>(_ view: V) -> NSSize {
    let host = NSHostingView(rootView: view)
    host.layoutSubtreeIfNeeded()
    return host.fittingSize
  }

  private func shell(contentHeight: CGFloat) -> NSSize {
    fittingSize(Color.clear.frame(width: contentWidth, height: contentHeight).tabRowShell())
  }

  func testTabRowShellHoldsRowHeightRegardlessOfContent() {
    XCTAssertEqual(shell(contentHeight: Chrome.tabHeight).height, Chrome.tabRowHeight, "セグメント高の中身")
    XCTAssertEqual(
      shell(contentHeight: Chrome.tabRowHeight * 4).height, Chrome.tabRowHeight, "行高を超える中身でも行高のまま")
  }

  func testChromeRowLaysOutToBarHeight() {
    let model = StatusRowModel()
    model.update(
      StatusRowModel.Snapshot(
        workspace: "ws", home: nil,
        strip: TabStrip(titles: ["a", "b"], tabIds: [0, 1], segments: [0..<2], colorIndices: [0]),
        selection: .tab(0), location: nil, rollup: []))

    let size = fittingSize(StatusRowView(model: model).frame(width: 800))

    XCTAssertEqual(size.height, Chrome.barHeight, "上段＋タブ行＝chrome 全高")
  }
}
