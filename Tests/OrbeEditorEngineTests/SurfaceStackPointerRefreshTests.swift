import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// ポインタの引き直し——ポインタは当たりが動きうるときだけ、出す 1 か所で 1 回引き直し、引く処理の中で並びが動けば動いた
/// 並びで引く。
@MainActor
final class SurfaceStackPointerRefreshTests: EngineTestCase {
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

  /// なめらかな送りを始める出す 1 回は、ポインタを送りの目的地ではなく送りの始まりの位置で引く——目的地の見出しへ入った
  /// 知らせもポインタの形の変化も出さず、ポインタの下の見出しのホバーは保つ。目的地は 1 画面の内で、送りは今の位置から
  /// 始まる。
  func testStartingAGlideRefreshesThePointerWhereTheGlideStarts() throws {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.place.reduceMotion = false
    let zones = (0..<12).map { $0 == 2 ? ButtonHeader(cursor: .crosshair) : ButtonHeader() }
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
    let local = CGPoint(x: 22, y: 15)
    window.pointer = stack.view.convert(local, to: nil)
    stack.flush()
    stack.place.view.refreshPointer()
    XCTAssertEqual(zones[0].events, [.entered("btn")], "前提: 先頭の見出しの押せる場所の上")
    XCTAssertEqual(NSCursor.current, NSCursor.pointingHand, "前提: 先頭の見出しの押せる場所の形")

    let glide = ScrollGlide(
      duration: 0.24, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
    stack.scroll(toSection: "s2", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()), "前提: 送っている")
    XCTAssertEqual(zones[2].events, [], "目的地の見出しへ入った知らせを出さない")
    XCTAssertEqual(zones[0].events, [.entered("btn")], "送りの始まりの位置の見出しのホバーを保つ")
    XCTAssertEqual(NSCursor.current, NSCursor.pointingHand, "目的地の見出しの形にしない")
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

  /// 窓の hit-test は、焦点を取らない所の上では焦点を取らない子に解ける（押下で焦点を移さない）。手前の view に遮られて
  /// いないかを見る引き方（→ `frontmostView(at:)`）だけは、焦点を取らない所の判定を省いて並びの view に解け、引き終われば
  /// 押下の振る舞いに戻る。
  func testTheFrontmostViewSkipsTheFocuslessHitOnlyWhileItIsAsked() throws {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let window = CountingPointerWindow(stack.view, width: 400, height: 150)
    addTeardownBlock { @MainActor in
      window.contentView = nil
      stack.close()
    }
    stack.setSections(
      [StackSection(id: "s0", header: .init(zone: ButtonHeader(), height: 36), body: .none)],
      layout: StackLayout())
    stack.flush()
    let view = stack.place.view
    let local = CGPoint(x: 22, y: 15)
    let point = view.convert(local, to: nil)
    XCTAssertTrue(view.takesNoFocus(at: local), "前提: 見出しの上は焦点を取らない")
    XCTAssertTrue(window.contentView?.hitTest(point) is FocuslessHitView)
    XCTAssertTrue(view.frontmostView(at: point) === view)
    XCTAssertTrue(window.contentView?.hitTest(point) is FocuslessHitView, "押下の振る舞いは変わらない")
  }

  /// ホバーを移す処理の中で、押せる場所に入った知らせを受けた側が並びの位置を置けば、同じ処理の後の当たりは置いた位置で引く
  /// （共有していた見せ方を使わない）。
  func testAHoverCallbackThatMovesTheStackIsSeenByTheRestOfThePointerScope() throws {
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
    stack.flush()
    let local = CGPoint(x: 22, y: 15)
    var seen: StackHit?
    zones[0].onEvent = { _ in
      stack.placePosition(SIMD2(0, 36))
      seen = stack.hit(at: local)
    }
    window.pointer = stack.view.convert(local, to: nil)
    stack.place.view.refreshPointer()
    guard case .header(let index, _) = seen else {
      return XCTFail("見出しの上: \(String(describing: seen))")
    }
    XCTAssertEqual(index, 1, "置いた位置の下の見出し")
  }

  private static func lines(_ prefix: String, _ count: Int) -> String {
    (0..<count).map { "let \(prefix)\($0) = \($0)" }.joined(separator: "\n")
  }
}

/// 押せる場所 1 つの見出しの絵（出入りを覚える）。
@MainActor
private final class ButtonHeader: SurfaceZone {
  let cursor: NSCursor
  var events: [ZoneEvent] = []
  var onEvent: ((ZoneEvent) -> Void)?

  init(cursor: NSCursor = .pointingHand) { self.cursor = cursor }

  func picture(width: CGFloat) -> ZonePicture {
    let button = ZoneButton(
      id: "btn", frame: CGRect(x: 10, y: 4, width: 24, height: 22), cursor: cursor)
    return ZonePicture(height: 36, layers: [(.zero, ZoneLayer(elements: [.button(button)]))])
  }

  func zone(_ event: ZoneEvent) {
    events.append(event)
    onEvent?(event)
  }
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
