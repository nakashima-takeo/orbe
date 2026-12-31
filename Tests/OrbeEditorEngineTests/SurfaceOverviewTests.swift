import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceOverviewTests: EngineTestCase {
  func testPressingTheMinimapOutsideTheSliderCentersThatLine() throws {
    let opened = try hosted(rows(2000, width: 400), wraps: false)
    opened.surface.scroll(toX: 300)
    XCTAssertEqual(opened.surface.scrollPosition.x, 300, "前提: 横へ送った")
    let area = opened.surface.surfaceLayout.minimap
    let placement = try XCTUnwrap(opened.surface.placementBox.read())
    let press = CGPoint(x: area.midX, y: 300)
    XCTAssertFalse(placement.sliderContains(y: press.y - area.minY), "前提: 帯の外")
    try mouse(opened, .leftMouseDown, at: press)
    let lines = opened.surface.viewportLines
    XCTAssertEqual(
      lines.first + lines.visible / 2, CGFloat(placement.line(atY: press.y - area.minY)),
      accuracy: 1e-6)
    XCTAssertEqual(opened.surface.scrollPosition.x, 300, "横位置は動かない")
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: press.x, y: press.y + 60))
    try mouse(opened, .leftMouseUp, at: CGPoint(x: press.x, y: press.y + 60))
    XCTAssertEqual(opened.surface.viewportLines.first, lines.first, "続くドラッグでは動かない")
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 0), "選択は動かない")
  }

  func testDraggingTheSliderMovesTheText() throws {
    let opened = try hosted(rows(2000))
    let area = opened.surface.surfaceLayout.minimap
    let placement = try XCTUnwrap(opened.surface.placementBox.read())
    let grab = CGPoint(x: area.midX, y: placement.sliderTop + placement.sliderHeight / 2)
    try mouse(opened, .leftMouseDown, at: grab)
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: grab.x, y: grab.y + 50))
    XCTAssertEqual(
      opened.surface.viewportLines.first, placement.firstLine(afterDragging: 50), accuracy: 1e-6)
    XCTAssertEqual(opened.surface.drawn.overview.drag, .minimap, "ドラッグ中は帯を濃く描く")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: grab.x, y: grab.y + 50))
    XCTAssertNil(opened.surface.drawn.overview.drag)
  }

  func testTheVerticalTrackJumpsAndDragsOn() throws {
    let opened = try hosted(rows(2000))
    let bar = opened.surface.surfaceLayout.verticalScrollbar
    let lines = opened.surface.viewportLines
    let before = ScrollbarGeometry(
      contentLines: 2001, firstLine: lines.first, visibleLines: lines.visible, height: bar.height)
    try mouse(opened, .leftMouseDown, at: CGPoint(x: bar.midX, y: 250))
    XCTAssertEqual(
      opened.surface.viewportLines.first, before.position(centeringSliderAt: 250), accuracy: 1e-6)
    let jumped = ScrollbarGeometry(
      contentLines: 2001, firstLine: opened.surface.viewportLines.first,
      visibleLines: lines.visible,
      height: bar.height)
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: bar.midX, y: 210))
    XCTAssertEqual(
      opened.surface.viewportLines.first, jumped.position(afterDragging: -40), accuracy: 1e-6)
    try mouse(opened, .leftMouseUp, at: CGPoint(x: bar.midX, y: 210))
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 0), "俯瞰の上では選ばない")
  }

  func testTheHorizontalScrollbarMovesSideways() throws {
    let opened = try hosted(rows(10, width: 400), wraps: false)
    let bar = opened.surface.surfaceLayout.horizontalScrollbar
    XCTAssertGreaterThan(opened.surface.scrollState().limits.maximum.x, 0, "前提: 横に続く")
    let thumbCenter = { () throws -> CGFloat? in
      let shot = try self.pixelShot(opened)
      let inked = stride(from: bar.minX, to: bar.maxX, by: 0.5).filter {
        shot.hasInk($0, bar.midY)
      }
      guard let first = inked.first, let last = inked.last else { return nil }
      return (first + last + 0.5) / 2 - bar.minX
    }
    let at = CGPoint(x: bar.minX + 300, y: bar.midY)
    try mouse(opened, .leftMouseDown, at: at)
    XCTAssertEqual(try XCTUnwrap(thumbCenter()), 300, accuracy: 1, "つまみの中央が押した所へ飛ぶ")
    XCTAssertGreaterThan(opened.surface.scrollPosition.x, 0)
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: at.x + 50, y: at.y))
    XCTAssertEqual(try XCTUnwrap(thumbCenter()), 350, accuracy: 1, "そのままドラッグで付いてくる")
    XCTAssertEqual(opened.surface.scrollPosition.y, 0, "縦は動かない")
    try mouse(opened, .leftMouseUp, at: CGPoint(x: at.x + 50, y: at.y))
    let short = try hosted(rows(40), wraps: false)
    let area = short.surface.surfaceLayout.horizontalScrollbar
    XCTAssertNil(
      short.surface.placed.view.overview.area(at: CGPoint(x: area.minX + 20, y: area.midY)),
      "横に続かなければ横スクロールバーは無い（本文として押せる）")
  }

  func testDropAutoscrollRunsOverTheHorizontalBarButNotOverTheRightColumn() throws {
    let opened = try hosted(rows(400, width: 400), wraps: false)
    let view = opened.surface.placed.view
    let layout = opened.surface.surfaceLayout
    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    addTeardownBlock { board.releaseGlobally() }
    board.clearContents()
    board.setString("x", forType: .string)
    let bar = layout.horizontalScrollbar
    let onBar = CGPoint(x: bar.minX + 100, y: bar.midY)
    XCTAssertEqual(view.overview.area(at: onBar), .horizontal, "前提: 下端の帯の中の横スクロールバー")
    let drag = FakeDraggingInfo(at: view.convert(onBar, to: nil), pasteboard: board)
    var now = CACurrentMediaTime()
    _ = view.draggingEntered(drag, now: now)
    now += 0.05
    _ = view.draggingUpdated(drag, now: now)
    XCTAssertGreaterThan(opened.surface.scrollPosition.y, 0, "横スクロールバーの上でも送る")

    drag.draggingLocation = view.convert(
      CGPoint(x: layout.minimap.midX, y: bar.midY), to: nil)
    let before = opened.surface.scrollPosition.y
    _ = view.draggingUpdated(drag, now: now)
    now += 0.3
    _ = view.draggingUpdated(drag, now: now)
    XCTAssertEqual(opened.surface.scrollPosition.y, before, "右列の上では送らない")
    drag.draggingLocation = view.convert(onBar, to: nil)
    _ = view.draggingUpdated(drag, now: now)
    XCTAssertEqual(opened.surface.scrollPosition.y, before, "戻った最初の出来事は時刻を取るだけ")
    now += 0.05
    _ = view.draggingUpdated(drag, now: now)
    XCTAssertGreaterThan(opened.surface.scrollPosition.y, before, "端の範囲の中で続く出来事は送る")
    view.draggingExited(drag)
  }

  func testTheOverviewStaysAtTheEdgeWhileTheTextIsPastIt() throws {
    let opened = try hosted(String(rows(400, width: 400).dropLast()), wraps: false)
    let minimap = opened.surface.surfaceLayout.minimap
    opened.surface.inputScope {
      opened.surface.placed.view.overview.pointerMoved(
        to: CGPoint(x: minimap.midX, y: 100), inside: true)
    }
    let maximum = opened.surface.scrollState().limits.maximum
    XCTAssertGreaterThan(maximum.x, 0, "前提: 横に続く")
    let cases: [(past: SIMD2<Double>, edge: SIMD2<Double>)] = [
      (SIMD2(0, -200), SIMD2(0, 0)), (SIMD2(0, maximum.y + 300), SIMD2(0, maximum.y)),
      (SIMD2(-150, 0), SIMD2(0, 0)), (SIMD2(maximum.x + 150, 0), SIMD2(maximum.x, 0)),
    ]
    for (past, edge) in cases {
      let beyond = try built(opened, at: past)
      let atEdge = try built(opened, at: edge)
      XCTAssertEqual(beyond.overview, atEdge.overview, "\(past) の俯瞰は \(edge) と同じ")
      XCTAssertNotEqual(beyond.text, atEdge.text, "前提: \(past) の本文は動いている")
    }
  }

  func testAFramePulledPastTheTopShowsTheOverviewAtTheTop() throws {
    let opened = try hosted(rows(400, width: 400))
    let layout = opened.surface.surfaceLayout
    opened.surface.inputScope {
      opened.surface.placed.view.overview.pointerMoved(
        to: CGPoint(x: layout.minimap.midX, y: 100), inside: true)
    }
    let rest = try pixelShot(opened)
    let now = CACurrentMediaTime()
    opened.surface.placed.scroll(
      ScrollInput(timestamp: now, delta: SIMD2(0, 0), precise: true, phase: .began))
    opened.surface.placed.scroll(
      ScrollInput(timestamp: now + 0.01, delta: SIMD2(0, 200), precise: true, phase: .changed))
    XCTAssertLessThan(opened.surface.placed.scroll.peek(at: now + 0.01).position.y, 0, "前提: 先頭より上")
    let pulled = try pixelShot(opened)
    var overview = 0
    var body = 0
    for y in stride(from: CGFloat(1), to: layout.minimap.maxY - 1, by: 1) {
      for x in stride(from: layout.minimap.minX + 1, to: layout.verticalScrollbar.maxX - 1, by: 1) {
        overview += pulled.rgb(x, y) == rest.rgb(x, y) ? 0 : 1
      }
      for x in stride(from: layout.text.minX + 1, to: layout.text.minX + 200, by: 2) {
        body += pulled.rgb(x, y) == rest.rgb(x, y) ? 0 : 1
      }
    }
    XCTAssertEqual(overview, 0, "俯瞰の列は先頭のコマと同じ")
    XCTAssertGreaterThan(body, 100, "前提: 本文はずれている")
    opened.surface.placed.scroll(
      ScrollInput(timestamp: now + 0.02, delta: SIMD2(0, 0), precise: true, phase: .ended))
  }

  private struct BuiltOverview: Equatable {
    var placement: MinimapLayout?
    var shapes: [SIMD4<Float>]
    var colors: [UInt32]
  }

  private struct Built: Equatable {
    var overview: BuiltOverview
    var text: [SIMD2<Float>]
  }

  private func built(_ opened: Opened, at position: SIMD2<Double>) throws -> Built {
    let id = opened.surface.id
    let placeID = opened.surface.placed.id
    opened.surface.flush()
    return try XCTUnwrap(
      RenderThread.shared.performAndWait { renderer -> Built? in
        guard let slot = renderer.slot(id), let place = renderer.place(placeID) else { return nil }
        let material = slot.material.read()
        guard let content = material.content else { return nil }
        let builder = FrameBuilder()
        let cache = LineLayoutCache()
        cache.beginFrame(version: content.version, tabColumns: material.tabColumns)
        builder.build(
          FrameBuilder.Source(
            material: material, position: position, limits: place.scroll.peek(at: 0).limits,
            caretVisible: false,
            pixels: Renderer.pixelSize(size: material.size, scale: material.scale),
            atlas: renderer.atlas(scale: material.scale, space: material.space),
            config: slot.config, minimapCells: slot.minimapCells, rulerRows: slot.rulerRows,
            motion: OverviewMotion(), time: 0, reduceMotion: place.box.read(\.reduceMotion),
            baselines: 0, previousPlacement: nil, zones: slot.zones),
          cache: cache, fonts: renderer.fonts)
        let shapes = builder.overviewShapes + builder.shadowShapes
        return Built(
          overview: BuiltOverview(
            placement: builder.minimap.placement, shapes: shapes.map(\.rect),
            colors: shapes.map(\.color)),
          text: builder.text.flatMap { $0.map(\.position) })
      })
  }

  func testTheOverviewIsPressedWithoutTakingTheFocus() throws {
    let opened = try hosted(rows(400, width: 400), wraps: false)
    let view = opened.surface.placed.view
    let layout = opened.surface.surfaceLayout
    let hit = { (point: CGPoint) in view.hitTest(view.convert(point, to: view.superview)) }
    let areas = [
      CGPoint(x: layout.minimap.midX, y: 300), CGPoint(x: layout.verticalScrollbar.midX, y: 300),
      CGPoint(x: layout.horizontalScrollbar.minX + 100, y: layout.horizontalScrollbar.midY),
    ]
    for point in areas {
      let target = try XCTUnwrap(hit(point), "\(point)")
      XCTAssertTrue(target !== view && target.isDescendant(of: view), "\(point) は子 view が当たる")
      XCTAssertFalse(target.acceptsFirstResponder, "\(point) を押しても焦点を取らない")
      XCTAssertTrue(target.trackingAreas.isEmpty, "子 view は見張りを持たない")
      XCTAssertEqual(opened.surface.hit(point)?.area, .overview, "\(point) のポインタは矢印")
    }
    view.updateTrackingAreas()
    let watch = try XCTUnwrap(view.trackingAreas.first { $0.owner === view })
    XCTAssertTrue(
      watch.options.isSuperset(of: [
        .inVisibleRect, .cursorUpdate, .mouseMoved, .mouseEnteredAndExited,
      ]),
      "並びの view の見張りが俯瞰の上も覆う")
    XCTAssertTrue(hit(CGPoint(x: layout.text.minX + 50, y: 100)) === view, "本文の上は並びの view")

    let target = try XCTUnwrap(hit(areas[1]))
    let before = opened.surface.viewportLines.first
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: view.convert(areas[1], to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    target.mouseDown(with: event)
    XCTAssertGreaterThan(opened.surface.viewportLines.first, before, "トラックの押下が俯瞰へ届く")
    target.mouseUp(with: event)
  }

  func testHoveringShowsTheThumbAndTheSlider() throws {
    let opened = try hosted(rows(2000))
    let layout = opened.surface.surfaceLayout
    let view = opened.surface.placed.view
    let thumbColor = { (shot: PixelShot) in
      shot.rgb(layout.verticalScrollbar.midX, 10)
    }
    let idle = try pixelShot(opened)
    XCTAssertEqual(thumbColor(idle), [0, 0, 0], "普段はつまみが無い")
    opened.surface.inputScope {
      view.overview.pointerMoved(to: CGPoint(x: layout.minimap.midX, y: 100), inside: true)
    }
    let hovering = try pixelShot(opened)
    XCTAssertNotEqual(thumbColor(hovering), [0, 0, 0], "本体の上ではつまみが見える")
    let placement = try XCTUnwrap(opened.surface.placementBox.read())
    XCTAssertTrue(
      hovering.hasInk(layout.minimap.maxX - 2, placement.sliderTop + 1), "ミニマップの上では帯が見える")
    opened.surface.inputScope {
      view.overview.pointerMoved(to: CGPoint(x: -10, y: -10), inside: false)
    }
    let left = try pixelShot(opened)
    XCTAssertEqual(thumbColor(left), [0, 0, 0], "本体から出ると消える（動きを減らす設定では時間を掛けない）")
    let after = try XCTUnwrap(opened.surface.placementBox.read())
    XCTAssertFalse(left.hasInk(layout.minimap.maxX - 2, after.sliderTop + 1), "帯も消える")
  }
}

@MainActor
final class OverviewMotionTests: XCTestCase {
  private let motion = SurfaceConfig.Overview(EngineTestCase.overviewStyle())
  private let initial = OverviewMotion.ScrollState(
    first: 0, visible: 20, contentLines: 100, x: 0, width: 500, range: 100)

  private func thumb(
    _ overview: OverviewMotion, at time: Double, state: OverviewMotion.ScrollState,
    baselines: Int = 0, input: OverviewInput = .init()
  ) -> Double {
    overview.thumbOpacity(
      at: time, state: state, baselines: baselines, input: input, motion: motion)
  }

  func testTheThumbAppearsOnScrollAndFadesAfterTheDelay() {
    let m = OverviewMotion()
    XCTAssertEqual(thumb(m, at: 0, state: initial), 0)
    XCTAssertFalse(m.animating)
    XCTAssertNil(m.wakeAt, "初回描画では消去の予約なし")
    var scrolled = initial
    scrolled.first = 5
    XCTAssertEqual(thumb(m, at: 1, state: scrolled), 0)
    XCTAssertEqual(thumb(m, at: 1.05, state: scrolled), 0.5, accuracy: 1e-9)
    XCTAssertEqual(m.wakeAt, 1.5)
    XCTAssertEqual(thumb(m, at: 1.4, state: scrolled), 1)
    XCTAssertFalse(m.animating)
    XCTAssertFalse(m.due(at: 1.4))
    XCTAssertTrue(m.due(at: 1.5))
    XCTAssertEqual(thumb(m, at: 1.5, state: scrolled), 1)
    XCTAssertEqual(thumb(m, at: 1.9, state: scrolled), 0.5, accuracy: 1e-9)
    XCTAssertTrue(m.animating)
    XCTAssertEqual(thumb(m, at: 2.3, state: scrolled), 0)
    XCTAssertFalse(m.animating)
    XCTAssertNil(m.wakeAt)
  }

  func testARebasedRangeDoesNotShowTheThumb() {
    let m = OverviewMotion()
    var wide = initial
    _ = thumb(m, at: 0, state: initial)
    wide.range = 300
    _ = thumb(m, at: 1, state: wide, baselines: 1)
    XCTAssertFalse(m.animating)
    XCTAssertNil(m.wakeAt, "横範囲の基準の再測定だけでは非表示")
    wide.range = 400
    _ = thumb(m, at: 2, state: wide, baselines: 1)
    XCTAssertEqual(m.wakeAt, 2.5, "同じ基準での横範囲の変化")
    wide.range = 500
    wide.width -= 100
    _ = thumb(m, at: 2.25, state: wide, baselines: 2)
    XCTAssertEqual(m.wakeAt, 2.75, "再測定と同時に起きた表示幅の変化")
  }

  func testLeavingOrReleasingEitherThumbOutsideStartsFadingImmediately() {
    for input in [OverviewInput(hovering: true), .init(drag: .vertical), .init(drag: .horizontal)] {
      let m = OverviewMotion()
      var scrolled = initial
      if input.drag == .horizontal { scrolled.x = 30 } else { scrolled.first = 3 }
      _ = thumb(m, at: 0, state: initial, input: input)
      XCTAssertEqual(thumb(m, at: 5, state: scrolled, input: input), 1, "\(input)")
      XCTAssertNil(m.wakeAt)
      XCTAssertEqual(thumb(m, at: 5.1, state: scrolled), 1)
      XCTAssertNil(m.wakeAt, "\(input)")
      XCTAssertEqual(thumb(m, at: 5.5, state: scrolled), 0.5, accuracy: 1e-9, "\(input)")
    }
  }

  func testReleasingTheMinimapOutsideKeepsTheScrollDeadlineForTheThumb() {
    let m = OverviewMotion()
    let drag = OverviewInput(drag: .minimap)
    _ = thumb(m, at: 0, state: initial, input: .init(hovering: true, drag: .minimap))
    _ = m.sliderOpacity(at: 0, shown: true, motion: motion)
    XCTAssertEqual(thumb(m, at: 0.125, state: initial, input: drag), 1)
    XCTAssertEqual(thumb(m, at: 0.95, state: initial, input: drag), 0, "帯の保持だけでは非表示")
    var scrolled = initial
    scrolled.first = 3
    XCTAssertEqual(thumb(m, at: 1, state: scrolled, input: drag), 0)
    XCTAssertEqual(m.wakeAt, 1.5)
    XCTAssertEqual(thumb(m, at: 1.25, state: scrolled), 1)
    XCTAssertEqual(m.sliderOpacity(at: 1.25, shown: false, motion: motion), 1)
    XCTAssertEqual(m.wakeAt, 1.5, "帯を離した後も最後のスクロールが起点")
    XCTAssertEqual(thumb(m, at: 1.375, state: scrolled), 1)
    XCTAssertEqual(m.sliderOpacity(at: 1.375, shown: false, motion: motion), 0)
    XCTAssertEqual(thumb(m, at: 1.5, state: scrolled), 1)
    XCTAssertNil(m.wakeAt)
    XCTAssertEqual(thumb(m, at: 1.9, state: scrolled), 0.5, accuracy: 1e-9)
  }
}

final class RulerRowsTests: XCTestCase {
  func testTheRowsAreShiftedByEditsAndRemappedOnlyWhenTheRangesChange() {
    let rows = RulerRows()
    var text = TextRope("a x\nb x\nc x\n")
    var highlights = Highlights()
    highlights.find = [NSRange(location: 2, length: 1), NSRange(location: 6, length: 1)]
    XCTAssertEqual(rows.find(highlights, text: text).rows, [0...0, 1...1])
    XCTAssertEqual(rows.remappedInFrame, 2)
    let edit = TextEdit(range: NSRange(location: 0, length: 0), replacement: "z\n")
    rows.receive([RowEdit(edit, in: text, version: 1)])
    text.replace(edit.range, with: edit.replacement)
    highlights.find = edit.track(highlights.find)
    XCTAssertEqual(rows.find(highlights, text: text).rows, [1...1, 2...2], "改行の分だけ下へずらす")
    XCTAssertEqual(rows.remappedInFrame, 0, "ずらした列と同じなら写し直さない")
    highlights.find = [NSRange(location: 10, length: 1)]
    XCTAssertEqual(rows.find(highlights, text: text).rows, [3...3])
    XCTAssertEqual(rows.remappedInFrame, 1, "検索語を変えれば写し直す")
  }
}
