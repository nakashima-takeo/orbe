import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceBodyInteractAndScrollTests {
  func testAdjustScrollClampsAndComposesWithSameTransactionFrameResize() throws {
    let text =
      (0..<120).map { "line \($0) " + String(repeating: "x", count: 80) }
      .joined(separator: "\n") + "\n"
    let opened = try open(text, name: "a.txt", size: CGSize(width: 300, height: 400), wraps: false)
    let stack = opened.stack
    _ = try stack.pixelShot()
    stack.scroll(toX: 80)
    stack.adjustScroll(by: 120)
    stack.flush()
    XCTAssertEqual(stack.shownPosition.x, 80, accuracy: 0.001, "横スクロール位置を保持")
    XCTAssertEqual(stack.shownPosition.y, 120, accuracy: 0.001)

    transactMetalTextSurfaces {
      stack.viewStateDidChange(
        size: CGSize(width: 300, height: 368), scale: 2, space: FrameMaterial.defaultSpace,
        visible: false)
      stack.adjustScroll(by: 32)
    }
    stack.flush()
    XCTAssertEqual(stack.verticalPosition, 152, accuracy: 0.001, "同一取引で +32 反映")
    XCTAssertEqual(stack.shownPosition.x, 80, accuracy: 0.001, "横スクロール位置を維持")

    stack.adjustScroll(by: -500)
    stack.flush()
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.001, "上端 0 にクランプ")

    let maxY = max(0, stack.limits().lastTop)
    stack.adjustScroll(by: 100_000)
    stack.flush()
    XCTAssertEqual(stack.verticalPosition, maxY, accuracy: 0.001, "下端 limits.maximum.y にクランプ")

    let spaceStack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    spaceStack.view.appearance = NSAppearance(named: .darkAqua)
    spaceStack.viewStateDidChange(
      size: CGSize(width: 300, height: 368), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    spaceStack.setSections(
      [StackSection(id: "body", body: .space(estimatedHeight: 1000))], layout: StackLayout())
    spaceStack.adjustScroll(by: 632)
    spaceStack.flush()
    XCTAssertEqual(spaceStack.verticalPosition, 632, accuracy: 0.001, "前提: 下端 (1000 - 368 = 632)")

    transactMetalTextSurfaces {
      spaceStack.viewStateDidChange(
        size: CGSize(width: 300, height: 400), scale: 2, space: FrameMaterial.defaultSpace,
        visible: false)
      spaceStack.adjustScroll(by: -32)
    }
    spaceStack.flush()
    XCTAssertEqual(
      spaceStack.verticalPosition, 600, accuracy: 0.001,
      "frame 拡大と同時に -32 しても先にクランプされて二重減算（568）にならない")
  }

  func testAdjustScrollBeforeFlushDoesNotClampPendingPositionToStaleLimits() {
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 300, height: 400), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [StackSection(id: "body", body: .space(estimatedHeight: 1000))], layout: StackLayout())
    stack.adjustScroll(by: 600)
    stack.flush()
    XCTAssertEqual(stack.verticalPosition, 600, accuracy: 0.001, "前提: 下端 600")

    stack.viewStateDidChange(
      size: CGSize(width: 300, height: 368), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.adjustScroll(by: 32)
    XCTAssertEqual(stack.verticalPosition, 632, accuracy: 0.001)
    stack.viewStateDidChange(
      size: CGSize(width: 300, height: 400), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.adjustScroll(by: -32)
    stack.flush()
    XCTAssertEqual(stack.verticalPosition, 600, accuracy: 0.001)
  }

  func testViewYReportsRowPositionAcrossSectionsScrollAndInvalidQueries() throws {
    let sectionSize = CGSize(width: 360, height: 240)
    let first = try open("f0\nf1\nf2\n", name: "f.txt", size: sectionSize, placed: false)
    let second = try open("s0\ns1\ns2\ns3\n", name: "s.txt", size: sectionSize, placed: false)
    let unmounted = try open("u0\n", name: "u.txt", size: sectionSize, placed: false)
    first.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())
    let old = InsertedText()
    _ = old.lines(["removed0"])
    second.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false),
      rows: SurfaceRows(
        insertions: [
          RowInsertion(
            line: 1, content: .lines([InsertedLine(line: 0, source: 0, numberSelectGroup: 2)]))
        ],
        spans: [
          LineSpan(line: 0),
          LineSpan(line: 1, numberSelectGroup: 2),
          LineSpan(line: 2),
        ],
        sources: [old]))

    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.viewStateDidChange(
      size: sectionSize, scale: 2, space: FrameMaterial.defaultSpace, visible: false)
    let headerH: CGFloat = 36
    stack.setSections(
      [
        StackSection(
          id: "s0", header: .init(zone: BoxZone(height: headerH, color: .gray), height: headerH),
          body: .surface(first.surface)),
        StackSection(
          id: "s1", header: .init(zone: BoxZone(height: headerH, color: .gray), height: headerH),
          body: .surface(second.surface)),
      ],
      layout: StackLayout())
    stack.flush()

    let sec1Top = CGFloat(stack.geometry.top(1)) + headerH
    let lineH = second.surface.config.lineHeight
    XCTAssertEqual(
      try XCTUnwrap(stack.viewY(of: .inserted(source: 0, line: 0), group: 2, in: second.surface)),
      sec1Top + lineH, accuracy: 0.5, "2 区画目の差し込み行 Y")
    XCTAssertEqual(
      try XCTUnwrap(stack.viewY(of: .document(1), group: 2, in: second.surface)),
      sec1Top + lineH * 2, accuracy: 0.5, "差し込み行の直後の文書行 Y")

    stack.adjustScroll(by: 40)
    stack.flush()
    XCTAssertEqual(
      try XCTUnwrap(stack.viewY(of: .document(1), group: 2, in: second.surface)),
      sec1Top + lineH * 2 - 40, accuracy: 0.5, "スクロール量ぶん減算される")
    XCTAssertNil(
      stack.viewY(of: .document(1), group: 1, in: second.surface), "group 不一致は nil")
    XCTAssertNil(
      stack.viewY(of: .document(0), group: 2, in: unmounted.surface), "未マウント面は nil")
  }

  func testAdjustScrollComposesMultipleCallsAndSameTurnAnchorShift() {
    let topZone = BoxZone(height: 500)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 320, height: 300), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(id: "top", body: .picture(topZone)),
        StackSection(id: "body", body: .space(estimatedHeight: 1500)),
      ], layout: StackLayout())
    stack.adjustScroll(by: 600)
    stack.flush()
    XCTAssertEqual(stack.verticalPosition, 600, accuracy: 0.001)

    stack.adjustScroll(by: 20)
    stack.adjustScroll(by: 30)
    stack.adjustScroll(by: -10)
    stack.flush()
    XCTAssertEqual(stack.verticalPosition, 640, accuracy: 0.001, "連続 adjustScroll が合算される")

    stack.adjustScroll(by: -32)
    topZone.height = 200
    stack.redrawZone(topZone)
    stack.flush()
    XCTAssertEqual(
      stack.verticalPosition, 308, accuracy: 0.001,
      "anchorShift(-300) と adjustScroll(-32) が両方合成される（640 - 300 - 32 = 308）")

    stack.adjustScroll(by: -32)
    stack.setSections(
      [StackSection(id: "body", body: .space(estimatedHeight: 1500))], layout: StackLayout())
    stack.flush()
    XCTAssertEqual(
      stack.verticalPosition, 76, accuracy: 0.001,
      "上側区画削除の anchorShift(-200) と adjustScroll(-32) が両方合成される（308 - 200 - 32 = 76）")
  }

  func testAdjustScrollComposesIntoPendingAndActiveGlideWithoutCancellingAnimation() {
    let glide = ScrollGlide(
      duration: 0.24, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
    let mid = BoxZone(height: 100)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.place.reduceMotion = false
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 400, height: 300), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(id: "lead", body: .space(estimatedHeight: 1000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "target", body: .space(estimatedHeight: 1000)),
      ], layout: StackLayout())
    stack.flush()

    stack.scroll(toSection: "target", motion: .smooth(glide))
    stack.adjustScroll(by: 32)
    XCTAssertEqual(stack.verticalPosition, 1132, accuracy: 0.001, "flush 前の読み取りも補正後目的地を返す")
    stack.flush()
    let t1 = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: t1), "保留中 .glide のアニメーションを殺さない")
    XCTAssertEqual(
      stack.place.scroll.peek(at: t1 + 1).position.y, 1132, accuracy: 0.001,
      "目的地へ +32 が合成されている")

    mid.height = 200
    stack.redrawZone(mid)
    stack.flush()
    let t2 = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: t2))
    XCTAssertEqual(
      stack.place.scroll.peek(at: t2 + 1).position.y, 1232, accuracy: 0.001,
      "高さ変化後も補正込みの目的地（1232）へ追従")

    stack.adjustScroll(by: -24)
    stack.flush()
    let t3 = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: t3), "進行中 .glide のアニメーションを殺さない")
    XCTAssertEqual(stack.place.scroll.peek(at: t3 + 1).position.y, 1208, accuracy: 0.001)

    stack.scroll(toSection: "lead")
    stack.flush()
    stack.scroll(toSection: "target", motion: .smooth(glide))
    stack.adjustScroll(by: 100_000)
    stack.flush()
    let t4 = CACurrentMediaTime()
    let maxY = max(0, stack.limits().lastTop)
    XCTAssertTrue(stack.place.scroll.isGliding(at: t4))
    XCTAssertEqual(stack.place.scroll.peek(at: t4 + 1).position.y, maxY, accuracy: 0.001)
  }
}
