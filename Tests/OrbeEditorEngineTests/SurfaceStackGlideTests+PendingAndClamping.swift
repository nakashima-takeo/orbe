import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 未 `flush` なめらか送りの実効位置・`stopGlide` 後の `viewport` 復帰・クランプ後の再拡大回復・出発点保持・Reduce Motion 一本化。
extension SurfaceStackGlideTests {
  /// 未 `flush` のなめらかな送り中に上の区画や内部の高さが変わっても、`flush()` 前の `shownPosition` と `scroll(toX:)` が最新位置を読む。
  func testPendingGlideShownPositionAndScrollToXReflectResizesBeforeFlush() throws {
    let glided = try makeStack(longLine: true)
    let (stack, mid, b) = (glided.stack, glided.mid, glided.b)
    let zone = BoxZone(height: 40)
    b.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 5, content: .zone(zone))]))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.measured(longestLine: 2000, version: nil))

    // 1. 区画の頭への未 flush glide 中に上の区画が伸びたら、flush 前の shownPosition と scroll(toX:) が新位置を見る。
    stack.scroll(toSection: "b", motion: .smooth(glide))
    mid.height = 400
    stack.redrawZone(mid)
    XCTAssertEqual(
      stack.shownPosition.y, 2500, accuracy: 0.001, "flush 前でも shownPosition が最新の上端を返す")
    stack.scroll(toX: 40)
    stack.flush()
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertEqual(stack.position.y, 2500, accuracy: 0.001, "scroll(toX:) が最新の上端で固定する")
    XCTAssertEqual(stack.position.x, 40, accuracy: 0.001)

    // 2. 区画内部への未 flush glide 中に区画内部の差し込みが伸びても、flush 前の shownPosition が最新位置を返す。
    stack.scroll(toSection: "lead")
    stack.flush()
    b.surface.reveal(
      from: RowPosition(line: 30), to: RowPosition(line: 31), policy: .center,
      motion: .smooth(glide))
    let beforeGrow = stack.shownPosition.y
    zone.height = 140
    b.surface.redrawZone(zone)
    XCTAssertEqual(
      stack.shownPosition.y, beforeGrow + 100, accuracy: 0.001,
      "flush 前でも内部伸び +100 を反映した shownPosition を返す")
  }

  /// 静止状態から未 `flush` の glide だけを `stopGlide()` で破棄したとき、先行更新された面の `viewport` と見えている区画が現在位置へ戻る。
  func testStopGlideOnPendingOnlyGlideRefreshesSurfaceViewportAndSections() throws {
    let glided = try makeStack()
    let (stack, b) = (glided.stack, glided.b)
    XCTAssertEqual(b.surface.viewport, .empty, "前提: 初期位置 y=0 では b は画面外")

    b.surface.reveal(
      from: RowPosition(line: 10), to: RowPosition(line: 11), policy: .center,
      motion: .smooth(glide))
    XCTAssertNotEqual(
      b.surface.viewport, .empty, "前提: 取引確定の announce で b.viewport が着地先へ先行更新される")
    XCTAssertTrue(stack.hasPendingGlide)

    stack.stopGlide()
    XCTAssertFalse(stack.hasPendingGlide)
    XCTAssertEqual(b.surface.viewport, .empty, "未 flush の glide 破棄で b.viewport が現在位置へ戻る")
    XCTAssertFalse(stack.visibleSections.contains("b"))

    stack.flush()
    XCTAssertEqual(stack.position.y, 0, accuracy: 0.001)
    XCTAssertEqual(b.surface.viewport, .empty)
  }

  /// なめらかな送り中に下方区画の一時縮小で目的地がクランプされた後、再拡大で元の目的地へ回復する。
  func testRetargetGlideRecoversAfterLimitsShrinkAndExpand() throws {
    let glided = try makeStack()
    let (stack, lead, mid, b) = (glided.stack, glided.lead, glided.mid, glided.b)
    let tail = BoxZone(height: 600)
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(lead)),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "b", body: .surface(b.surface)),
        StackSection(id: "tail", body: .picture(tail)),
      ], layout: StackLayout())
    stack.flush()

    // b の上端 2200 を目的地にする（末尾に 600pt の tail があり初期 lastTop >= 2200）。
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 2200, accuracy: 0.001,
      "前提: 初期はクランプされず 2200 が目的地")

    // tail を縮めて lastTop を 2200 未満にする（ScrollPhysics の to.y がクランプされる）。
    let shortTail = BoxZone(height: 0)
    stack.updateSections(
      [
        StackSection(id: "b", body: .picture(BoxZone(height: 200))),
        StackSection(id: "tail", body: .picture(shortTail)),
      ], layout: StackLayout())
    stack.flush()
    let clamped = stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y
    XCTAssertLessThan(clamped, 2200, "前提: 縮小中は目的地が上限へクランプされる")

    // まだ送り中に tail が再拡大すれば、committedY のクランプ値との差分から 2200 へ回復する。
    shortTail.height = 600
    stack.redrawZone(shortTail)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 2200, accuracy: 0.001,
      "再拡大で元の目的地 2200 へ回復する")
  }

  /// 末尾の未用意区画（`.space`）で初期クランプされた後に末尾が実体化して伸びると、本来の目的地へ回復する。
  func testRetargetGlideRecoversWhenTrailingSpaceExpandsAfterInitialClamp() throws {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.place.reduceMotion = false
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(BoxZone(height: 100))),
        StackSection(id: "gap", body: .space(estimatedHeight: 1000)),
        StackSection(id: "target", body: .picture(BoxZone(height: 200))),
        StackSection(id: "tail", body: .space(estimatedHeight: 100)),
      ], layout: StackLayout())
    stack.flush()

    // target の上端は 1100 だが、全体 1400・見えている高さ 600 のため初期 lastTop = 800 でクランプされる。
    stack.scroll(toSection: "target", motion: .smooth(glide))
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 800, accuracy: 0.001,
      "前提: 末尾 .space が短いため初期目的地は 800 にクランプされる")

    // 末尾区画が実体化して高さ 800 になれば lastTop = 1500 >= 1100 となり 1100 へ追従する。
    stack.updateSections(
      [StackSection(id: "tail", body: .picture(BoxZone(height: 800)))], layout: StackLayout())
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 1100, accuracy: 0.001,
      "末尾拡大で本来の目的地 1100 へ回復する")
  }

  /// 未 `flush` のなめらかな送り中に現在表示中区画の先頭より上が伸びても、`pending.shift` が積まれて出発点がワープしない。
  func testKeepFirstVisibleLineShiftsOriginDuringPendingGlide() throws {
    let lines = (0..<80).map { "let r\($0) = \($0)" }.joined(separator: "\n")
    let opened = try open(lines, size: CGSize(width: 800, height: 400))
    let (surface, stack) = (opened.surface, opened.stack)
    stack.place.reduceMotion = false
    let topZone = BoxZone(height: 40)
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 5, content: .zone(topZone))]))
    surface.scroll(toFirstLine: 10)
    stack.flush()
    let startY = stack.position.y
    XCTAssertGreaterThan(startY, 0, "前提: 先頭は 0 より下")

    // 1 画面以内の行へなめらかに送る（未 flush）。
    surface.reveal(
      from: RowPosition(line: 25), to: RowPosition(line: 26), policy: .center,
      motion: .smooth(glide))
    let targetBefore = stack.shownPosition.y
    XCTAssertLessThan(
      abs(targetBefore - startY), 400, "前提: 1 画面以内なので現在位置そのものが出発点になる")

    // flush 前に現在見えている先頭（行 10）より上の差し込みを +100 伸ばす。
    topZone.height = 140
    surface.redrawZone(topZone)
    let beforeFlush = CACurrentMediaTime()
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: beforeFlush).position.y, startY + 100, accuracy: 0.001,
      "出発点 from が +100 追従しワープしない")
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, targetBefore + 100,
      accuracy: 0.001, "目的地も +100 追従する")
  }

  /// `SurfacePlace.reduceMotion` が `PlaceMaterial` を通じて文書の形の俯瞰描画へ単一の源として届く——
  /// `view` 未ロードの初期載置・`view` ロード後の別面差し替え・`true -> false` 載せ戻しの全経路で整合する。
  func testPlaceReduceMotionIsSingleSourceForDocumentOverview() throws {
    let size = CGSize(width: 800, height: 400)
    let first = try open(rows(200), size: size, placed: false)
    let second = try open(rows(200), size: size, placed: false)
    let docStack = MetalSurfaceStack(style: Self.style(), overview: .document)
    docStack.viewStateDidChange(
      size: size, scale: 2, space: FrameMaterial.defaultSpace, visible: false)

    // (1) view 未ロードのまま reduceMotion = true → setSections で PlaceMaterial と描画結果へ反映される。
    docStack.place.reduceMotion = true
    docStack.setSections(
      [StackSection(id: 0, body: .surface(first.surface))], layout: StackLayout())
    docStack.place.flush()
    XCTAssertNil(docStack.place.viewIfLoaded, "前提: view 未ロード経路")
    XCTAssertTrue(docStack.place.box.read(\.reduceMotion), "PlaceMaterial.reduceMotion が true")
    _ = try stackShot(docStack, at: 10)
    first.surface.scroll(toFirstLine: 20)
    XCTAssertNotEqual(
      thumbColor(try stackShot(docStack, at: 11), of: first.surface), [0, 0, 0],
      "view 未ロード経路でも reduceMotion == true で変化直後のコマにつまみが即描画される")

    // (2) view ロード後に別面へ差し替えても reduceMotion == true が反映される。
    let view = docStack.place.view
    view.appearance = NSAppearance(named: .darkAqua)
    docStack.setSections(
      [StackSection(id: 0, body: .surface(second.surface))], layout: StackLayout())
    docStack.place.flush()
    XCTAssertTrue(
      docStack.place.box.read(\.reduceMotion), "別面差し替え後も PlaceMaterial.reduceMotion が true")
    _ = try stackShot(docStack, at: 20)
    second.surface.scroll(toFirstLine: 30)
    XCTAssertNotEqual(
      thumbColor(try stackShot(docStack, at: 21), of: second.surface), [0, 0, 0],
      "別面差し替え後も reduceMotion == true で変化直後のコマにつまみが即描画される")

    // (3) true -> false へ戻して最初の面を載せ戻すと false が反映され、fadeIn により変化直後のコマは濃さ 0 になる。
    // また面切替初回で OverviewPointer.written が初期化され、既定値の OverviewInput でも古い hovering を上書きできる。
    first.surface.write { $0.overview.hovering = true }
    first.surface.flush()
    docStack.place.reduceMotion = false
    docStack.setSections(
      [StackSection(id: 0, body: .surface(first.surface))], layout: StackLayout())
    view.overview.pointerMoved(to: CGPoint(x: -10, y: -10), inside: false)
    docStack.place.flush()
    XCTAssertFalse(
      docStack.place.box.read(\.reduceMotion), "true -> false が PlaceMaterial へ反映される")
    XCTAssertFalse(
      first.surface.drawn.overview.hovering,
      "面切替初回の write が既定値でも抑止されず古い hovering を上書きする")
    _ = try stackShot(docStack, at: 30)
    // t=30 の載せ戻しで位置変化が記録され、hideDelay（0.5s）後の t=31 でフェードアウト開始、fadeOut（0.8s）後の t=32 で消える。
    _ = try stackShot(docStack, at: 31)
    XCTAssertEqual(
      thumbColor(try stackShot(docStack, at: 32), of: first.surface), [0, 0, 0],
      "前提: フェードアウト後につまみが消えている")
    first.surface.scroll(toFirstLine: 40)
    XCTAssertEqual(
      thumbColor(try stackShot(docStack, at: 33), of: first.surface), [0, 0, 0],
      "true -> false 載せ戻しでは fadeIn のため変化直後のコマはつまみ濃さ 0")
    XCTAssertNotEqual(
      thumbColor(try stackShot(docStack, at: 33.1), of: first.surface), [0, 0, 0],
      "fadeIn 経過後にはつまみが描かれる")
  }

  private func stackShot(_ stack: MetalSurfaceStack, at time: Double) throws -> PixelShot {
    let id = stack.place.id
    stack.place.flush()
    let image = try XCTUnwrap(
      RenderThread.shared.performAndWait {
        Transfer(
          value: $0.snapshot(
            id, at: time, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
      }
      .value)
    return PixelShot(
      bytes: GlyphPixelTests.pixels(image), width: image.width, height: image.height)
  }

  private func thumbColor(_ shot: PixelShot, of surface: MetalTextSurface) -> [Int] {
    let bar = surface.surfaceLayout.verticalScrollbar
    let geometry = ScrollbarGeometry(
      contentLines: surface.contentLines, firstLine: surface.viewportLines.first,
      visibleLines: surface.viewportLines.visible, height: bar.height)
    return shot.rgb(bar.midX, bar.minY + geometry.sliderPosition + geometry.sliderLength / 2)
  }

  /// 進行中の `.glide` がある状態で別区画への `.glide` を積んだ直後に後者区画が列から消えても、
  /// 進行中の目的地へのリターゲット・保持と相対縦補正の合成が落ちないこと。
  func testRemovedPendingGlideSectionPreservesRunningGlideTargetAndDelta() throws {
    let glided = try makeStack()
    let (stack, lead, mid, b) = (glided.stack, glided.lead, glided.mid, glided.b)
    let extra = BoxZone(height: 100)
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(lead)),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "b", body: .surface(b.surface)),
        StackSection(id: "extra", body: .picture(extra)),
      ], layout: StackLayout())
    stack.flush()

    // b への .glide を開始。
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()))

    // 同一ターンで extra への .glide を積んでから extra を削除し、mid を +300 伸ばす（delta == 0）。
    stack.scroll(toSection: "extra", motion: .smooth(glide))
    mid.height = 400
    stack.redrawZone(mid)
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(lead)),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    stack.flush()
    let t1 = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: t1), "進行中の b への送りが継続する")
    XCTAssertEqual(
      stack.place.scroll.peek(at: t1 + 1).position.y, 2500, accuracy: 0.001,
      "b の新しい上端 2500 へリターゲットされ glideTarget も保持される")

    // 続けて同じ条件に adjustScroll(+32) が重なっても即時ワープへ落ちずアニメーション継続＋+32 合成。
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(lead)),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "b", body: .surface(b.surface)),
        StackSection(id: "extra", body: .picture(extra)),
      ], layout: StackLayout())
    stack.scroll(toSection: "extra", motion: .smooth(glide))
    stack.adjustScroll(by: 32)
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(lead)),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    stack.flush()
    let t2 = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: t2), "delta != 0 でも進行中アニメーションを殺さない")
    XCTAssertEqual(stack.place.scroll.peek(at: t2 + 1).position.y, 2532, accuracy: 0.001)
  }
}
