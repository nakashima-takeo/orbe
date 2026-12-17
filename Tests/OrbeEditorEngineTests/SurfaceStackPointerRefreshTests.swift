import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 位置が変わった後の道とポインタの引き直し——確定の間の並びの見せ方は 1 回だけ求めて配り、ポインタは当たりが動きうるときだけ、
/// 出す 1 か所で 1 回引き直す。
@MainActor
final class SurfaceStackPointerRefreshTests: EngineTestCase {
  /// 確定の間に配る見せ方は、出す前に置いた位置か出した回数が変われば求め直し、変わらなければ同じ値を返す。
  func testShownCacheFollowsPendingPositionAndFlushes() throws {
    let s = try makeStack(a: Self.lines("a", 30), b: Self.lines("b", 40), height: 200)
    let cache = StackShownCache()
    XCTAssertEqual(cache.shown(of: s.stack).position.y, 0)
    s.stack.placePosition(SIMD2(0, 120))
    XCTAssertEqual(cache.shown(of: s.stack).position.y, 120, "置いた位置で求め直す")
    s.stack.flush()
    let flushed = cache.shown(of: s.stack)
    XCTAssertEqual(flushed.position.y, 120, "出した後も同じ位置")
    XCTAssertTrue(s.stack.isCurrent(flushed))
  }

  /// 見出しの押せる場所の上にポインタがある並びでは、位置が動いた出す 1 回ごとにポインタを 1 回だけ引き、位置も区画も動かない
  /// 出す 1 回では引かない。
  func testHeaderStackRefreshesThePointerOncePerMove() throws {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let zones = (0..<12).map { _ in ButtonHeader() }
    let window = CountingPointerWindow(stack.view, width: 400, height: 150)
    addTeardownBlock { @MainActor in
      window.contentView = nil
      stack.close()
    }
    stack.setSections(
      zones.enumerated().map {
        StackSection(id: "s\($0)", header: .init(zone: $1, height: 36), body: .none)
      },
      layout: StackLayout())
    window.pointer = stack.view.convert(CGPoint(x: 22, y: 15), to: nil)
    stack.flush()
    stack.place.view.refreshPointer()
    XCTAssertEqual(zones[0].events, [.entered("btn")], "前提: 先頭の見出しの押せる場所の上")

    window.reads = 0
    stack.invalidate()
    stack.flush()
    XCTAssertEqual(window.reads, 0, "位置も区画も動かなければ引かない")

    stack.place.view.scrollPageDown(nil)
    stack.flush()
    XCTAssertEqual(window.reads, 1, "動いた出す 1 回で 1 回だけ引く")
    XCTAssertEqual(zones[0].events, [.entered("btn"), .exited("btn")])
  }

  /// ホバー中の見出しが近くの区画から外れて描かれなくなっても、その見出しの絵へ出たことを知らせる。
  func testAHeaderThatStopsBeingDrawnHearsThePointerLeave() throws {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let zones = (0..<200).map { _ in ButtonHeader() }
    let window = CountingPointerWindow(stack.view, width: 400, height: 150)
    addTeardownBlock { @MainActor in
      window.contentView = nil
      stack.close()
    }
    stack.setSections(
      zones.enumerated().map {
        StackSection(id: "s\($0)", header: .init(zone: $1, height: 36), body: .none)
      },
      layout: StackLayout())
    window.pointer = stack.view.convert(CGPoint(x: 22, y: 15), to: nil)
    stack.flush()
    stack.place.view.refreshPointer()
    XCTAssertEqual(zones[0].events, [.entered("btn")], "前提: 先頭の見出しの押せる場所の上")

    stack.scroll(toSection: "s150")
    stack.flush()
    XCTAssertNil(stack.headers[0], "前提: 先頭の見出しは近くの区画の外で描かれない")
    XCTAssertEqual(zones[0].events, [.entered("btn"), .exited("btn")])
    XCTAssertEqual(zones[150].events, [.entered("btn")])
  }

  /// 見出しも絵も持たず、ポインタの下で当たりの変わる面も無い文書の並びは、スクロールしてもポインタを引かない。
  func testDocumentStackDoesNotRefreshThePointerWhileScrolling() throws {
    let opened = try open(Self.lines("x", 200), size: CGSize(width: 400, height: 150))
    let stack = opened.stack
    let window = CountingPointerWindow(stack.view, width: 400, height: 150)
    addTeardownBlock { @MainActor in window.contentView = nil }
    window.pointer = stack.view.convert(CGPoint(x: 100, y: 50), to: nil)
    stack.flush()
    window.reads = 0
    stack.place.view.scrollPageDown(nil)
    stack.flush()
    XCTAssertGreaterThan(stack.position.y, 0, "前提: 動いた")
    XCTAssertEqual(window.reads, 0)
  }

  /// 当たりの表の比べ方——写し直しても同じ押せる場所なら同じ、押せる場所の id か矩形が違えば違う。
  func testZoneHitsCompareOnlyTheTargets() {
    let painter = ZonePainter()
    let look = ZonePainter.Look(
      appearance: NSAppearance(named: .darkAqua)!, space: FrameMaterial.defaultSpace, scale: 2)
    let hits = { (id: String, x: CGFloat) in
      painter.paint(
        ZonePicture(
          height: 36,
          layers: [
            (
              .zero,
              ZoneLayer(elements: [
                .button(ZoneButton(id: id, frame: CGRect(x: x, y: 4, width: 24, height: 22)))
              ])
            )
          ]),
        look, serial: { _ in 0 }
      ).hits
    }
    XCTAssertTrue(hits("a", 10).hasSameTargets(as: hits("a", 10)))
    XCTAssertFalse(hits("a", 10).hasSameTargets(as: hits("b", 10)))
    XCTAssertFalse(hits("a", 10).hasSameTargets(as: hits("a", 12)))
  }

  private static func lines(_ prefix: String, _ count: Int) -> String {
    (0..<count).map { "let \(prefix)\($0) = \($0)" }.joined(separator: "\n")
  }
}

/// 押せる場所 1 つの見出しの絵（出入りを覚える）。
@MainActor
private final class ButtonHeader: SurfaceZone {
  var events: [ZoneEvent] = []

  func picture(width: CGFloat) -> ZonePicture {
    let button = ZoneButton(id: "btn", frame: CGRect(x: 10, y: 4, width: 24, height: 22))
    return ZonePicture(height: 36, layers: [(.zero, ZoneLayer(elements: [.button(button)]))])
  }

  func zone(_ event: ZoneEvent) { events.append(event) }
}

/// key の窓として振る舞い、置いたポインタの位置を返し、その位置を読んだ回数を数える窓。
private final class CountingPointerWindow: NSWindow {
  var pointer = NSPoint.zero
  var reads = 0

  init(_ view: NSView, width: CGFloat, height: CGFloat) {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless],
      backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    contentView = view
  }

  override var mouseLocationOutsideOfEventStream: NSPoint {
    reads += 1
    return pointer
  }

  override var isKeyWindow: Bool { true }
}
