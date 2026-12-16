import AppKit
import GhosttyKit
import XCTest

@testable import Orbe

/// `SurfaceView+Mouse` の前面ビュー遮蔽（`ownsPointer(at:)`）を、any-event マウスレポートを有効にした
/// 実 libghostty + PTY で守る。
///
/// 壊れると何が起きるか。`⌥` 透かし中や検索バー・前面オーバーレイに覆われた領域上で、
/// 背面端末へホバーや TUI のマウス移動レポートが貫通する。
final class SurfacePointerTests: OrbeTestCase {
  /// 前面ビュー（`⌥` 透かしの器）に覆われた座標での `mouseEntered` / `mouseMoved` は libghostty へ
  /// 送出されず、露出している座標では SGR マウス移動レポートが届く（対の確認）。
  @MainActor
  func testPointerEnterAndMoveAreBlockedWhenCoveredByAFrontView() throws {
    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 800, height: 500))
    let dump = try dump(.mouseReport, window: window)
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()

    let surface = try XCTUnwrap(dump.tab.surface)
    let ptr = try XCTUnwrap(surface.surfacePtr)
    XCTAssertTrue(ghostty_surface_mouse_captured(ptr), "前提: 端末アプリがマウス移動レポートを有効化している")

    let p1 = surface.convert(NSPoint(x: 120, y: surface.bounds.midY), to: nil)
    let p2 = surface.convert(NSPoint(x: 240, y: surface.bounds.midY), to: nil)
    XCTAssertTrue(window.contentView?.hitTest(p1) === surface, "前提: 露出領域は端末がポインタを持つ")

    // 1. 対の肯定（露出時）: mouseEntered / mouseMoved が SGR マウス移動レポートとして PTY へ届く。
    surface.mouseEntered(with: try makeEnterEvent(at: p1, in: window))
    assertSGRMouseMove(try XCTUnwrap(dump.next()), label: "露出時の mouseEntered")
    surface.mouseMoved(with: try makeMoveEvent(at: p2, in: window))
    assertSGRMouseMove(try XCTUnwrap(dump.next()), label: "露出時の mouseMoved")

    // 2. 否定（前面ビュー遮蔽時）: ⌥ 透かし中は端末が見えていても前面の器が hitTest を遮り、
    //    mouseEntered / mouseMoved は libghostty へ送られない（直後のキー 'a' が割り込み無しで先頭に届く）。
    dump.controller.toggleEditorFace()
    dump.tab.group.view.show(.peek, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertFalse(dump.tab.terminal!.isHiddenOrHasHiddenAncestor, "前提: 透かし中は端末が見える")
    XCTAssertTrue(window.contentView?.hitTest(p1) !== surface, "前提: 透かし中は前面の器がポインタを遮る")

    surface.mouseEntered(with: try makeEnterEvent(at: p1, in: window))
    surface.mouseMoved(with: try makeMoveEvent(at: p2, in: window))
    PhysicalKey.a.type(into: surface)
    XCTAssertEqual(
      dump.next(), TtyDumpTab.hex("a"),
      "前面ビュー遮蔽中の mouseEntered / mouseMoved はマウスレポートを送出しない")

    // 3. 遮蔽解除後は再び露出領域の mouseMoved が届く。
    dump.tab.group.view.show(.tab, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.contentView?.hitTest(p1) === surface, "前提: 遮蔽解除後は端末がポインタを持つ")
    surface.mouseMoved(with: try makeMoveEvent(at: p1, in: window))
    assertSGRMouseMove(try XCTUnwrap(dump.next()), label: "遮蔽解除後の mouseMoved")
  }

  private func makeEnterEvent(at point: NSPoint, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .mouseEntered, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 1, trackingNumber: 1, userData: nil))
  }

  private func makeMoveEvent(at point: NSPoint, in window: NSWindow) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: point, modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 2, clickCount: 0, pressure: 0))
  }

  private func assertSGRMouseMove(
    _ hex: String, label: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    var bytes: [UInt8] = []
    var idx = hex.startIndex
    while idx < hex.endIndex {
      let next = hex.index(idx, offsetBy: 2)
      guard let byte = UInt8(hex[idx..<next], radix: 16) else {
        return XCTFail("\(label): 16 進デコード失敗 \(hex)", file: file, line: line)
      }
      bytes.append(byte)
      idx = next
    }
    let decoded = String(bytes: bytes, encoding: .utf8) ?? ""
    XCTAssertTrue(
      decoded.hasPrefix("\u{1b}[<35;") && decoded.hasSuffix("M"),
      "\(label): SGR マウス移動レポートが届くこと（実際: \(decoded)）", file: file, line: line)
  }
}
