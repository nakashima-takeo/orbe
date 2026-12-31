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

  private func drawnTabs(_ window: NSWindow) -> [NSRect] {
    func tabs(_ view: NSView) -> [NSRect] {
      let own = view is MiddleClickCatcher.CatcherView ? [view.convert(view.bounds, to: nil)] : []
      return own + view.subviews.flatMap(tabs)
    }
    return window.contentView.map(tabs)?.sorted { $0.minX < $1.minX } ?? []
  }

  func testClosingSingletonSegmentWhileRenderedDrawsTheRemainingTabs() {
    let model = StatusRowModel()
    model.update(snapshot(["home", "alpha", "beta", "beta", "plain"], active: 1))
    let window = host(model)
    XCTAssertEqual(drawnTabs(window).count, 5, "前提: 5 枚を描いている")

    model.update(snapshot(["home", "beta", "beta", "plain"], active: 1))
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertEqual(drawnTabs(window).count, 4, "閉じた後の 4 枚を描く")
  }

  func testClosingGroupedTabsRestoresTheRemainingWidthsAndClearsTheEmptyStrip() throws {
    let model = StatusRowModel()
    model.strip = TabStrip(
      titles: Array(repeating: "workspace", count: 24), segments: [0..<12, 12..<24], jobStart: 1)
    model.selection = .tab(23)
    let window = host(model)
    XCTAssertEqual(drawnTabs(window).count, 24)

    model.strip = TabStrip(titles: ["a", "long-running-job"], jobStart: 1)
    model.selection = .tab(1)
    flush(window)
    let tabs = drawnTabs(window)
    XCTAssertEqual(tabs.count, 2)
    let first = try XCTUnwrap(tabs.first)
    let last = try XCTUnwrap(tabs.last)
    XCTAssertGreaterThan(last.width, first.width)
    XCTAssertEqual(
      last.maxX, try XCTUnwrap(window.contentView).bounds.maxX - first.minX, accuracy: 0.5)

    model.strip = TabStrip()
    model.selection = .empty
    flush(window)
    XCTAssertTrue(drawnTabs(window).isEmpty)
  }

  func testJobTabsStayAtTheRightEndWhicheverTabIsSelected() throws {
    let model = StatusRowModel()
    model.strip = TabStrip(
      titles: ["left", "next", "a", "b", "c"], segments: [0..<1, 1..<2, 2..<4, 4..<5],
      jobStart: 2)
    model.selection = .tab(0)
    let window = host(model)
    let tabs = drawnTabs(window)
    XCTAssertEqual(tabs.count, 5)
    let margin = try XCTUnwrap(tabs.first).minX
    XCTAssertEqual(
      try XCTUnwrap(tabs.last).maxX, try XCTUnwrap(window.contentView).bounds.maxX - margin,
      accuracy: 0.5)

    for selected in 2...4 {
      model.selection = .tab(selected)
      window.contentView?.layoutSubtreeIfNeeded()
      let drawn = drawnTabs(window)
      XCTAssertLessThan(drawn[1].minX, tabs[1].minX, "「＋」が消えていない")
      XCTAssertEqual(drawn.suffix(3), tabs.suffix(3), "\(selected) を選ぶとずれる")
    }
  }

  func testCrowdedJobTabWithGlyphKeepsRoomForBothMarks() throws {
    let count = 20
    let glyphs: [AgentStateIcon.Kind?] =
      [.working] + Array(repeating: nil, count: count - 3) + [.working, nil]
    let model = StatusRowModel()
    model.strip = TabStrip(
      titles: Array(repeating: "very-long-tab-name", count: count),
      glyphs: glyphs, jobStart: count - 2)
    model.selection = .tab(0)
    let window = host(model)
    let tabs = drawnTabs(window)
    XCTAssertEqual(tabs.count, count)
    XCTAssertEqual(tabs[0].width, Chrome.tabMinWidth, accuracy: 0.5, "状態グリフだけのタブ")
    XCTAssertEqual(tabs[1].width, Chrome.tabMinWidth, accuracy: 0.5, "印もグリフも無いタブ")
    XCTAssertEqual(tabs[count - 1].width, Chrome.tabMinWidth, accuracy: 0.5, "ジョブの印だけのタブ")
    XCTAssertEqual(tabs[count - 2].width, 50, accuracy: 0.5, "状態グリフとジョブの印の両方があるタブ")
    XCTAssertLessThan(tabs[count - 2].maxX, tabs[count - 1].minX, "隣のセルに重ならない")
  }

  private final class DoubleClickRecordingWindow: NSWindow {
    private(set) var miniaturizeCount = 0
    private(set) var zoomCount = 0

    override func miniaturize(_ sender: Any?) { miniaturizeCount += 1 }
    override func zoom(_ sender: Any?) { zoomCount += 1 }
  }

  func testDoubleClickOnDragAreaReadsAppPreferences() throws {
    let model = StatusRowModel()
    model.update(snapshot(["alpha"], active: 0))
    let window = holdUntilTestEnds(
      DoubleClickRecordingWindow(
        contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 800, height: 500)),
        styleMask: [.borderless], backing: .buffered, defer: false))
    let hosting = NSHostingView(rootView: StatusRowView(model: model))
    hosting.frame = NSRect(x: 0, y: 0, width: 800, height: Chrome.barHeight)
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()

    let point = NSPoint(x: 400, y: Chrome.barHeight - Chrome.headerHeight / 2)
    let dragView = try XCTUnwrap(hosting.hitTest(point), "ヘッダー空き領域にドラッグ領域がある")
    let doubleClick = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 2,
        pressure: 1))
    let prefs = try XCTUnwrap(AppPreferences.current as? InMemoryPreferences)

    prefs.set("Minimize", forKey: "AppleActionOnDoubleClick")
    dragView.mouseDown(with: doubleClick)
    XCTAssertEqual(window.miniaturizeCount, 1)
    XCTAssertEqual(window.zoomCount, 0)

    prefs.set("None", forKey: "AppleActionOnDoubleClick")
    dragView.mouseDown(with: doubleClick)
    XCTAssertEqual(window.miniaturizeCount, 1)
    XCTAssertEqual(window.zoomCount, 0)

    prefs.set(nil, forKey: "AppleActionOnDoubleClick")
    dragView.mouseDown(with: doubleClick)
    XCTAssertEqual(window.miniaturizeCount, 1)
    XCTAssertEqual(window.zoomCount, 1)
  }
}
