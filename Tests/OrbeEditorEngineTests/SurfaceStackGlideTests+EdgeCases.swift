import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// なめらかな送りの境界条件——Reduce Motion・未 flush の別区画／並列区画リサイズ・単一面の内部高さ変化追従・
/// キー／つまみ／通過点一致の停止・`scroll(toX:)`・`NSWorkspace` オブザーバ解除。
extension SurfaceStackGlideTests {
  /// `reduceMotion == true` のときは `.smooth(glide)` でも動きを始めず一瞬で目的地へ着く。
  func testReduceMotionLandsSmoothScrollImmediately() throws {
    let glided = try makeStack()
    let (stack, b) = (glided.stack, glided.b)
    stack.place.reduceMotion = true

    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertEqual(stack.position.y, 2200, accuracy: 0.001)

    b.surface.reveal(
      from: RowPosition(line: 30), to: RowPosition(line: 31), policy: .center,
      motion: .smooth(glide))
    stack.flush()
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertGreaterThan(stack.position.y, 2200)
  }

  /// 未 flush のなめらかな送りの間に上の区画や並列区画の高さが変わっても、目的地の offset が二重加算されない。
  func testPendingGlideDoesNotDoubleCountResizeFromUpperOrPairedSections() throws {
    let text = (0..<40).map { "let line\($0) = \($0)" }.joined(separator: "\n")
    let upper = try openForStack(text)
    let left = try openForStack(text)
    let right = try openForStack(text)
    let zoneUpper = BoxZone(height: 40)
    let zonePair = BoxZone(height: 40)
    upper.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 5, content: .zone(zoneUpper))]))
    left.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 5, content: .gap(zonePair))]))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 5, content: .zone(zonePair))]))

    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.place.reduceMotion = false
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(id: "upper", body: .surface(upper.surface)),
        StackSection(id: "pair", body: .pair(left: left.surface, right: right.surface)),
      ], layout: StackLayout(leftWidth: 400))
    stack.flush()

    let initialPairTop = stack.geometry.top(1)
    stack.scroll(toSection: "pair", motion: .smooth(glide))
    zoneUpper.height = 240
    upper.surface.redrawZone(zoneUpper)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, initialPairTop + 200,
      accuracy: 0.001, "上の区画の伸び +200 が 1 回だけ反映される")

    // 並列区画の内部へなめらかに送る未 flush 中に、同区画の差し込みを +100 伸ばす。
    stack.scroll(toSection: "upper")
    stack.flush()
    right.surface.reveal(
      from: RowPosition(line: 30), to: RowPosition(line: 31), policy: .center,
      motion: .smooth(glide))
    let beforeGrow = try XCTUnwrap(
      stack.resolveScroll(at: CACurrentMediaTime(), shift: 0, limits: stack.limits()).position?.y)
    zonePair.height = 140
    right.surface.redrawZone(zonePair)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, beforeGrow + 100,
      accuracy: 0.001, "並列区画の内部伸び +100 が左右で二重加算されない")
  }

  /// 単一面（`overview == .document`）のなめらかな送り中に内部の高さが変わっても、目的地より上の変化だけ追従する。
  func testSingleSurfaceGlideFollowsInternalHeightChanges() throws {
    let lines = (0..<80).map { "let r\($0) = \($0)" }.joined(separator: "\n")
    let opened = try open(lines, size: CGSize(width: 800, height: 400))
    let (surface, stack) = (opened.surface, opened.stack)
    stack.place.reduceMotion = false
    let topZone = BoxZone(height: 40)
    let midZone = BoxZone(height: 40)
    let lowZone = BoxZone(height: 40)
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [
        RowInsertion(line: 5, content: .zone(topZone)),
        RowInsertion(line: 20, content: .zone(midZone)),
        RowInsertion(line: 70, content: .zone(lowZone)),
      ]))
    stack.flush()

    // 見えている先頭（行 10）より上（行 5）と、先頭と目的地（行 50）の間（行 20）の変化に追従し、下（行 70）は無視する。
    surface.scroll(toFirstLine: 10)
    stack.flush()
    surface.reveal(
      from: RowPosition(line: 50), to: RowPosition(line: 51), policy: .center,
      motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    let target0 = stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y

    topZone.height = 140
    surface.redrawZone(topZone)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, target0 + 100,
      accuracy: 0.001, "先頭より上の伸び（pending.shift）が古い offset で打ち消されない")

    midZone.height = 120
    surface.redrawZone(midZone)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, target0 + 180,
      accuracy: 0.001, "先頭と目的地の間の伸びにも追従する")

    lowZone.height = 200
    surface.redrawZone(lowZone)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, target0 + 180,
      accuracy: 0.001, "目的地より下の変化では動かない")
  }

  /// 上向きのなめらかな送り中に、目的地と現在位置の間の差し込みが伸びても目的地は押し下げられない。
  func testUpwardSingleSurfaceGlideIsNotPushedDownByGrowthBelowTarget() throws {
    let lines = (0..<80).map { "let r\($0) = \($0)" }.joined(separator: "\n")
    let opened = try open(lines, size: CGSize(width: 800, height: 400))
    let (surface, stack) = (opened.surface, opened.stack)
    stack.place.reduceMotion = false
    let between = BoxZone(height: 40)
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 40, content: .zone(between))]))
    surface.scroll(toFirstLine: 60)
    stack.flush()

    surface.reveal(
      from: RowPosition(line: 15), to: RowPosition(line: 16), policy: .center,
      motion: .smooth(glide))
    stack.flush()
    let expected = stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y

    between.height = 200
    surface.redrawZone(between)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, expected, accuracy: 0.001,
      "目的地より下の伸びで上向き目的地が押し下げられない")
  }

  /// `reveal` を起こさない打鍵（`keySurface == nil` と読むだけ面の文字キー）で `keyDown` の `stopGlide()` が途中位置に止める。
  func testKeyDownWithoutRevealStopsGlideWithAndWithoutKeySurface() throws {
    let glided = try makeStack()
    let (stack, b) = (glided.stack, glided.b)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.view
    window.makeFirstResponder(stack.responder)
    stack.place.reduceMotion = false
    addTeardownBlock { @MainActor in window.contentView = nil }

    let sendKey = { (chars: String, keyCode: UInt16) throws in
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: CACurrentMediaTime(),
          windowNumber: window.windowNumber, context: nil, characters: chars,
          charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode))
      stack.place.view.keyDown(with: event)
    }

    stack.keySurface = nil
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    try sendKey("\u{F701}", 125)
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()), "keySurface なしの打鍵で止まる")
    XCTAssertLessThan(stack.position.y, 2200, "着地せず途中位置で止まる")

    stack.scroll(toSection: "lead")
    stack.flush()
    b.surface.isEditable = false
    stack.keySurface = b.surface
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    try sendKey("a", 0)
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()), "読むだけ面の文字打鍵で止まる")
    XCTAssertLessThan(stack.position.y, 2200, "着地せず途中位置で止まる")
  }

  /// つまみ押下・通過点と一致する一瞬の `reveal` は進行中の送りを止め、なめらかな再 `reveal` は止めない。
  func testThumbPressAndInstantRevealStopGlideWithoutStoppingSmoothReReveal() throws {
    let glided = try makeStack()
    let stack = glided.stack
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.view
    window.makeFirstResponder(stack.responder)
    stack.place.reduceMotion = false
    addTeardownBlock { @MainActor in window.contentView = nil }

    // 1. つまみ押下で止まる。
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    let thumbRect = try XCTUnwrap(stack.thumb(.vertical)?.rect)
    let thumbCenter = CGPoint(x: thumbRect.midX, y: thumbRect.midY)
    let press = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: stack.place.view.convert(thumbCenter, to: nil),
        modifierFlags: [], timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    stack.place.view.mouseDown(with: press)
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()), "つまみ押下で送りが止まる")
    stack.cancelPress()

    // 2. 通過中の画面内への一瞬の reveal は止まり、なめらかな再 reveal は止まらない。
    let opened = try open(
      (0..<120).map { "let s\($0) = \($0)" }.joined(separator: "\n"),
      size: CGSize(width: 800, height: 400))
    opened.stack.place.reduceMotion = false
    opened.surface.reveal(
      from: RowPosition(line: 80), to: RowPosition(line: 81), policy: .center,
      motion: .smooth(glide))
    opened.stack.flush()
    let currentLine = Int(
      opened.surface.scrollPosition.y / Double(opened.surface.config.lineHeight))
    let inView = RowPosition(line: currentLine + 2)
    opened.surface.reveal(from: inView, to: inView, policy: .minimal, motion: .smooth(glide))
    opened.stack.flush()
    XCTAssertTrue(
      opened.stack.place.scroll.isGliding(at: CACurrentMediaTime()),
      "通過点と一致するなめらかな再 reveal で止まらない")

    opened.surface.reveal(from: inView, to: inView, policy: .minimal, motion: .instant)
    opened.stack.flush()
    XCTAssertFalse(
      opened.stack.place.scroll.isGliding(at: CACurrentMediaTime()),
      "通過点と一致する一瞬の reveal でその位置に止まる")
  }

  /// 文書の形の縦スクロールバーつまみ押下でも進行中の送りが止まる。
  func testDocumentScrollbarThumbPressStopsGlide() throws {
    let opened = try open(
      (0..<120).map { "let d\($0) = \($0)" }.joined(separator: "\n"),
      size: CGSize(width: 800, height: 400))
    let (surface, stack) = (opened.surface, opened.stack)
    stack.place.reduceMotion = false
    surface.reveal(
      from: RowPosition(line: 90), to: RowPosition(line: 91), policy: .center,
      motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    let bar = surface.surfaceLayout.verticalScrollbar
    let lines = surface.viewportLines
    let geom = ScrollbarGeometry(
      contentLines: surface.contentLines, firstLine: lines.first, visibleLines: lines.visible,
      height: bar.height)
    let point = CGPoint(x: bar.midX, y: bar.minY + geom.sliderPosition + geom.sliderLength / 2)
    XCTAssertTrue(stack.place.view.overview.mouseDown(at: point))
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
  }

  /// `scroll(toX:)` は `placePosition` 経由で未 flush のなめらかな送りを消す。
  func testScrollToXClearsPendingGlide() throws {
    let glided = try makeStack(longLine: true)
    let (stack, mid) = (glided.stack, glided.mid)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.scroll(toX: 40)
    XCTAssertFalse(stack.hasPendingGlide, "placePosition 経由で未 flush の glide が消える")
    mid.height = 400
    stack.redrawZone(mid)
    stack.flush()
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()), "glide は発動しない")
    XCTAssertEqual(
      stack.position.y, 2200, accuracy: 0.001, "横スクロール時に確定した縦位置が保持される")
  }

  /// `MetalTextView` を窓から外すと `NSWorkspace.shared.notificationCenter` のオブザーバも解除される。
  func testRemovingViewFromWindowDetachesWorkspaceObserver() throws {
    let stack = try makeStack().stack
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.view
    let system = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let inverted = !system
    stack.place.reduceMotion = inverted
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    nextTurn()
    XCTAssertEqual(
      stack.place.reduceMotion, system, "前提: 窓に載っている間は NSWorkspace の通知が反映される")

    window.contentView = nil
    stack.place.reduceMotion = inverted
    NSWorkspace.shared.notificationCenter.post(
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    nextTurn()
    XCTAssertEqual(
      stack.place.reduceMotion, inverted, "窓から外した view に NSWorkspace の通知が残存しない")
  }
}
