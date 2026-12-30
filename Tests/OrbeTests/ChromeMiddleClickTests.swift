import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

final class ChromeMiddleClickTests: OrbeTestCase {
  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  func testMiddleClickDuringRenameEndsEditingOnlyWhenTheRenamedTabShifts() {
    let wc = WindowController()
    wc.session.newTab()
    wc.session.newTab()
    wc.session.select(1)
    wc.beginTabRename()
    XCTAssertEqual(wc.statusModel.editingIndex, 1, "前提: 改名中")

    wc.statusModel.onCloseTab(2)
    XCTAssertEqual(wc.statusModel.editingIndex, 1, "位置が変わらなければ編集は続く")

    wc.statusModel.onCloseTab(0)

    XCTAssertNil(wc.statusModel.editingIndex, "編集は畳まれる")
    XCTAssertEqual(wc.current.tabs.count, 1, "中クリックしたタブは閉じる")
  }

  func testMiddleClickIgnoresOutOfRangeIndex() {
    let wc = WindowController()
    wc.session.newTab()
    let before = wc.current.tabs.count

    wc.statusModel.onCloseTab(before)
    wc.statusModel.onCloseTab(-1)

    XCTAssertEqual(wc.current.tabs.count, before, "範囲外はタブ集合を変えない")
  }

  func testMiddleButtonEventOnTabClosesThatTab() throws {
    let wc = WindowController()
    wc.session.newTab()
    wc.session.newTab()
    let window = try mount(wc)
    placeOffscreen(window)
    let catchers = try tabCatchers(in: window)
    XCTAssertEqual(catchers.count, 3, "catcher はタブ 1 枚に 1 つ載る")
    let active = wc.activeTab
    let survivors = [wc.current.tabs[0], wc.current.tabs[2]]

    window.sendEvent(try otherDown(button: 2, at: center(of: catchers[1])))

    XCTAssertEqual(wc.current.tabs.count, 2, "配送された中クリックがタブを閉じる")
    XCTAssertTrue(
      zip(wc.current.tabs, survivors).allSatisfy { $0 === $1 }, "閉じたのはクリック座標のタブだけ")
    XCTAssertTrue(wc.activeTab === active, "アクティブタブは切り替わらない")
  }

  func testSideButtonEventDoesNotCloseTab() throws {
    let wc = WindowController()
    wc.session.newTab()
    let window = try mount(wc)
    placeOffscreen(window)
    let catcher = try XCTUnwrap(tabCatchers(in: window).first, "先頭タブの catcher")
    let point = center(of: catcher)
    let side = try otherDown(button: 3, at: point)

    XCTAssertFalse(
      try hitTest(point, in: window) is MiddleClickCatcher.CatcherView,
      "サイドボタン配送中は catcher が hitTest に出ない")
    window.sendEvent(side)
    XCTAssertEqual(wc.current.tabs.count, 2, "配送してもタブは閉じない")

    catcher.otherMouseDown(with: side)
    XCTAssertEqual(wc.current.tabs.count, 2, "catcher 自身も中ボタン以外を弾く")
  }

  func testLeftButtonEventsPassThroughCatcher() throws {
    let wc = WindowController()
    wc.session.newTab()
    let window = try mount(wc)
    let catcher = try XCTUnwrap(tabCatchers(in: window).first, "先頭タブの catcher")
    let point = center(of: catcher)

    for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged] {
      try setCurrentLeftEvent(type, at: point)
      let hit = try XCTUnwrap(try hitTest(point, in: window), "タブ中心は誰かが受ける")
      XCTAssertFalse(hit is MiddleClickCatcher.CatcherView, "\(type) の配送中は catcher が素通しする")
    }
  }

  private func mount(_ wc: WindowController) throws -> NSWindow {
    wc.flushChrome()
    let window = NSWindow(
      contentRect: NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 800, height: 500)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = try XCTUnwrap(wc.window.contentView, "SwiftUI ルートの contentView")
    window.contentView?.layoutSubtreeIfNeeded()
    return holdUntilTestEnds(window)
  }

  private func tabCatchers(in window: NSWindow) throws -> [MiddleClickCatcher.CatcherView] {
    let host = try XCTUnwrap(window.contentView, "chrome ルート")
    var found: [MiddleClickCatcher.CatcherView] = []
    func walk(_ view: NSView) {
      if let catcher = view as? MiddleClickCatcher.CatcherView { found.append(catcher) }
      view.subviews.forEach(walk)
    }
    walk(host)
    return found.sorted { $0.convert(.zero, to: host).x < $1.convert(.zero, to: host).x }
  }

  private func center(of view: NSView) -> NSPoint {
    view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
  }

  private func hitTest(_ point: NSPoint, in window: NSWindow) throws -> NSView? {
    try XCTUnwrap(window.contentView, "chrome ルート").hitTest(point)
  }

  private func otherDown(button: Int, at point: NSPoint) throws -> NSEvent {
    let flip = try screenFlipOrigin()
    let cg = try XCTUnwrap(
      CGEvent(
        mouseEventSource: SyntheticInput.source, mouseType: .otherMouseDown,
        mouseCursorPosition: CGPoint(x: point.x, y: flip - point.y), mouseButton: .center),
      "otherMouseDown の CGEvent")
    cg.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
    return try makeCurrent(try XCTUnwrap(NSEvent(cgEvent: cg), "NSEvent へ変換"))
  }

  private func screenFlipOrigin() throws -> CGFloat {
    let probe = try XCTUnwrap(
      CGEvent(
        mouseEventSource: SyntheticInput.source, mouseType: .mouseMoved, mouseCursorPosition: .zero,
        mouseButton: .left), "座標校正の CGEvent")
    return try XCTUnwrap(NSEvent(cgEvent: probe), "座標校正の NSEvent").locationInWindow.y
  }

  private func setCurrentLeftEvent(_ type: NSEvent.EventType, at point: NSPoint) throws {
    _ = try makeCurrent(
      try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
          eventNumber: 0, clickCount: 1, pressure: 1), "\(type) のイベント"))
  }

  private func makeCurrent(_ event: NSEvent) throws -> NSEvent {
    NSApp.postEvent(event, atStart: true)
    let got = try XCTUnwrap(
      NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true),
      "投入したイベントの取り出し")
    XCTAssertEqual(got.type, event.type, "取り出したのは投入したイベント")
    XCTAssertEqual(got.buttonNumber, event.buttonNumber, "取り出したのは投入したイベント")
    return got
  }
}
