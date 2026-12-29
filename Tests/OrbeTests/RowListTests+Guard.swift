import AppKit
import XCTest

@testable import Orbe

extension RowListTests {
  private func hostShown(anchor: RowListAnchor<Int>?) -> Hosted {
    let hosted = host(rowCount: 10)
    hosted.source.anchor = anchor
    placeOffscreen(hosted.window)
    return hosted
  }

  private func send(_ type: NSEvent.EventType, _ hosted: Hosted, at point: NSPoint) {
    NSApp.sendEvent(.mouse(type, at: hosted.list.convert(point, to: nil), in: hosted.window))
  }

  private var control: NSPoint { NSPoint(x: 185, y: 50) }

  func testWhileHoldingThePressReachesTheSameControlOfTheHeldRow() {
    let hosted = hostShown(anchor: RowListAnchor(pressed: 2, successor: 3))
    send(.leftMouseDown, hosted, at: control)
    send(.leftMouseDown, hosted, at: control)
    XCTAssertEqual(hosted.source.clicks, ["press 2 0", "press 2 0"])
  }

  func testWhenTheHeldRowIsNotUnderThePointerPressesInsideTheControlAreDropped() {
    let hosted = hostShown(anchor: RowListAnchor(pressed: 99, successor: 1))
    send(.leftMouseDown, hosted, at: control)
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(hosted.list.visibleRect.minY, 0, "前提: 留めきれずに原点のまま")
    send(.leftMouseDown, hosted, at: control)
    XCTAssertEqual(hosted.source.clicks, ["press 2 0"], "ポインタの下の行 2 の部品は働かない")
  }

  func testWithoutAHeldRowPressesInsideTheControlAreDroppedUntilTheGuardEnds() {
    let hosted = hostShown(anchor: RowListAnchor(pressed: 99, successor: nil))
    send(.leftMouseDown, hosted, at: control)
    send(.leftMouseDown, hosted, at: control)
    XCTAssertEqual(hosted.source.clicks, ["press 2 0"], "留める行が無ければ捨てる")
    send(.mouseMoved, hosted, at: NSPoint(x: control.x + 3, y: control.y + 3))
    send(.leftMouseDown, hosted, at: control)
    XCTAssertEqual(hosted.source.clicks, ["press 2 0"], "枠の中で動いても守りのまま")

    send(.mouseMoved, hosted, at: NSPoint(x: 100, y: control.y))
    send(.leftMouseDown, hosted, at: control)
    XCTAssertEqual(hosted.source.clicks.count, 2, "枠の外へ動けば終わる")
    send(.leftMouseDown, hosted, at: NSPoint(x: 20, y: control.y))
    send(.leftMouseDown, hosted, at: control)
    XCTAssertEqual(hosted.source.clicks.suffix(2), ["click 2", "press 2 0"], "枠の外を押せば終わる")
    NSApp.sendEvent(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: hosted.window.windowNumber, context: nil, characters: "a",
        charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!)
    send(.leftMouseDown, hosted, at: control)
    XCTAssertEqual(hosted.source.clicks.last, "press 2 0", "キーで終わる")
    XCTAssertEqual(hosted.source.clicks.count, 5)
  }

  func testAPressOnADisabledControlKeepsTheHoldAndTheGuard() {
    let hosted = host(rowCount: 3)
    placeOffscreen(hosted.window)
    hosted.source.anchor = RowListAnchor(pressed: 99, successor: 2)
    let point = NSPoint(x: 185, y: 30)
    send(.leftMouseDown, hosted, at: point)
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(hosted.list.visibleRect.minY, 20, "前提: 行 2 を留めている")
    XCTAssertEqual(hosted.list.frame.height, 120, "前提: 下に 40 の空き")

    hosted.source.disabledRows = [2]
    hosted.rows.update(rowsVersion: 2, selection: nil, emoji: nil, wantsFocus: false)
    let held = NSPoint(x: point.x, y: point.y + 20)
    send(.leftMouseDown, hosted, at: held)
    XCTAssertEqual(hosted.source.clicks, ["press 1 0"], "押せない部品は源へ渡らない")
    XCTAssertEqual(hosted.list.visibleRect.minY, 20, "原点を保つ")
    XCTAssertEqual(hosted.list.frame.height, 120, "空きを保つ")

    let spot = hosted.list.convert(held, to: nil)
    let local = hosted.rows.convert(spot, from: nil)
    let catcher = Catcher(frame: NSRect(x: local.x - 20, y: local.y - 20, width: 40, height: 40))
    hosted.rows.addSubview(catcher)
    NSApp.sendEvent(.mouse(.leftMouseDown, at: spot, in: hosted.window))
    XCTAssertEqual(catcher.downs, 0, "守りは続く")
  }

  func testTheGuardDropsAPressOnAViewThatCameUnderThePointer() {
    let hosted = hostShown(anchor: RowListAnchor(pressed: 2, successor: 3))
    send(.leftMouseDown, hosted, at: control)
    let spot = hosted.list.convert(control, to: nil)
    let catcher = Catcher(frame: NSRect(x: spot.x - 20, y: spot.y - 20, width: 40, height: 40))
    hosted.rows.addSubview(catcher)
    NSApp.sendEvent(.mouse(.leftMouseDown, at: spot, in: hosted.window))
    XCTAssertEqual(catcher.downs, 0, "列の外の view に届かない")
    XCTAssertEqual(hosted.source.clicks, ["press 2 0"])
    NSApp.sendEvent(.mouse(.mouseMoved, at: NSPoint(x: 10, y: 10), in: hosted.window))
    NSApp.sendEvent(.mouse(.leftMouseDown, at: spot, in: hosted.window))
    XCTAssertEqual(catcher.downs, 1, "守りが終われば届く")
  }

  final class Catcher: NSView {
    private(set) var downs = 0
    override func mouseDown(with event: NSEvent) { downs += 1 }
  }
}
