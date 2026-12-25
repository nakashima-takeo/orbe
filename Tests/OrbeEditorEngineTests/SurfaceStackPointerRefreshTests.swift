import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceStackPointerRefreshTests: EngineTestCase {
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

  func testStartingAGlideRefreshesThePointerWhereTheGlideStarts() throws {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let zones = (0..<12).map { $0 == 2 ? ButtonHeader(cursor: .crosshair) : ButtonHeader() }
    let window = CountingPointerWindow(stack.view, width: 400, height: 150)
    stack.place.reduceMotion = false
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
