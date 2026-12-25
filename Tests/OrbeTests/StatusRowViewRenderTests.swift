import AppKit
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class StatusRowViewRenderTests: OrbeTestCase {
  private func snapshot(_ keys: [String], active: Int) -> StatusRowModel.Snapshot {
    var segments: [Range<Int>] = []
    var start = 0
    for i in keys.indices where i + 1 == keys.count || keys[i + 1] != keys[i] {
      segments.append(start..<(i + 1))
      start = i + 1
    }
    return StatusRowModel.Snapshot(
      workspace: "ws", home: nil,
      strip: TabStrip(
        titles: keys, tabIds: Array(keys.indices), segments: segments,
        colorIndices: segments.map { WorktreeColor.index(forKey: keys[$0.lowerBound]) }),
      selection: .tab(active), location: nil, rollup: [])
  }

  private func host(_ model: StatusRowModel) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 800, height: 500)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(rootView: StatusRowView(model: model))
    hosting.frame = NSRect(x: 0, y: 0, width: 800, height: Chrome.barHeight)
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    return holdUntilTestEnds(window)
  }

  private func drawnTabs(_ window: NSWindow) -> Int {
    func count(_ view: NSView) -> Int {
      (view is MiddleClickCatcher.CatcherView ? 1 : 0) + view.subviews.reduce(0) { $0 + count($1) }
    }
    return window.contentView.map(count) ?? 0
  }

  func testClosingSingletonSegmentWhileRenderedDrawsTheRemainingTabs() {
    let model = StatusRowModel()
    model.update(snapshot(["home", "alpha", "beta", "beta", "plain"], active: 1))
    let window = host(model)
    XCTAssertEqual(drawnTabs(window), 5, "前提: 5 枚を描いている")

    model.update(snapshot(["home", "beta", "beta", "plain"], active: 1))
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertEqual(drawnTabs(window), 4, "閉じた後の 4 枚を描く")
  }
}
