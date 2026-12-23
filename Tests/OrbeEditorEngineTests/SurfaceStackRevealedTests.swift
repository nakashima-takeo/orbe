import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 見せた区画（見せる操作の宛先の区画）を、利用者が操作するまで画面の同じ所に保つ。並びは、高さ 100 の先頭の絵・高さ 2000 の
/// 空き・高さ 100 の途中の絵・10 行の面（6 行目の前に高さ 60 の絵の差し込み。上端 2200、高さ 240）・高さ 100 の末尾の絵で、
/// 見えている高さは 600。どの宛先を見せても、見えている上端の区画は空きで、伸ばすのは途中の絵で、その空きと宛先の間に在る。
///
/// 壊れると何が起きるか: 「表示」で移った先のファイルが、上に並ぶファイルの中身が後から揃ったときに、画面の下へ押し出されて
/// 消える。利用者がスクロールして読み始めた後も、前に見せたファイルに合わせて、読んでいる所が動く。
@MainActor
final class SurfaceStackRevealedTests: EngineTestCase {
  private let glide = SurfaceStackRevealedTests.glide(0.24)

  private static func glide(_ duration: Double) -> ScrollGlide {
    ScrollGlide(
      duration: duration, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
  }

  @MainActor
  private struct Scene {
    let stack: MetalSurfaceStack
    let mid: BoxZone
    let b: Opened
    let inserted: BoxZone
    let sections: [StackSection]

    /// 区画 `id` の上端の、画面の上端からの位置（なめらかな送りは着いた後の位置）。
    func top(of id: String) throws -> Double {
      let index = try XCTUnwrap(stack.index(of: AnyHashable(id)))
      let settled = stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y
      return stack.geometry.top(index) - settled
    }

    func growMid() {
      mid.height += 150
      stack.redrawZone(mid)
    }

    /// 送り終わるまで待つ（出さないので、送りの目的地は残る）。
    func waitForLanding() {
      XCTAssertTrue(
        sleepUntil(5) { !stack.place.scroll.isGliding(at: CACurrentMediaTime()) }, "前提: 送り終わる")
    }
  }

  private func makeScene() throws -> Scene {
    let b = try openForStack((0..<10).map { "let b\($0) = \($0)" }.joined(separator: "\n"))
    let inserted = BoxZone(height: 60)
    b.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 5, content: .zone(inserted))]))
    let mid = BoxZone(height: 100)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.place.reduceMotion = false
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    let sections = [
      StackSection(id: "lead", body: .picture(BoxZone(height: 100))),
      StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
      StackSection(id: "mid", body: .picture(mid)),
      StackSection(id: "b", body: .surface(b.surface)),
      StackSection(id: "tail", body: .picture(BoxZone(height: 100))),
    ]
    stack.setSections(sections, layout: StackLayout())
    stack.flush()
    return Scene(stack: stack, mid: mid, b: b, inserted: inserted, sections: sections)
  }

  /// 見せる操作と、その宛先の区画。
  private struct Reveal {
    let name: String
    let section: String
    let run: @MainActor (Scene, ScrollMotion) -> Void
  }

  private let reveals = [
    Reveal(name: "区画の頭", section: "tail") { $0.stack.scroll(toSection: "tail", motion: $1) },
    Reveal(name: "行の範囲", section: "b") {
      $0.b.surface.reveal(
        from: RowPosition(line: 7), to: RowPosition(line: 8), policy: .minimal, motion: $1)
    },
    Reveal(name: "絵の差し込みの中の範囲", section: "b") {
      $0.b.surface.reveal($0.inserted, from: 0, to: 60, policy: .minimal, motion: $1)
    },
  ]

  /// 上の区画が伸びる時機。
  private enum Growth: CaseIterable {
    case beforeFlush, whileGliding, atLanding, afterLanding
  }

  /// 見せた区画は、上の区画が、位置を出す前・送る途中・送り終わりを扱うのと同じ出す 1 回・着いた後のどこで伸びても、
  /// 伸びなかったときと同じ所に見える。
  func testTheRevealedSectionStaysInPlaceWheneverAnUpperSectionGrows() throws {
    for reveal in reveals {
      let still = try makeScene()
      reveal.run(still, .instant)
      still.stack.flush()
      let expected = try still.top(of: reveal.section)
      XCTAssertEqual(still.stack.visibleSections.first, "gap", "前提: 見せた区画は見えている上端の区画でない")
      for (motion, reduceMotion) in [
        (ScrollMotion.instant, false), (.smooth(glide), false), (.smooth(glide), true),
      ] {
        for growth in Growth.allCases {
          let scene = try makeScene()
          scene.stack.place.reduceMotion = reduceMotion
          reveal.run(scene, motion)
          if growth != .beforeFlush { scene.stack.flush() }
          if growth == .atLanding || growth == .afterLanding { scene.waitForLanding() }
          if growth == .afterLanding {
            scene.stack.flush()
            XCTAssertNil(scene.stack.glideTarget, "前提: 着いた後")
          }
          scene.growMid()
          scene.stack.flush()
          XCTAssertEqual(
            try scene.top(of: reveal.section), expected, accuracy: 0.001,
            "\(reveal.name)・\(motion)・視差効果を減らす \(reduceMotion)・\(growth)")
        }
      }
    }
  }

  /// 範囲がもう見えていて位置を動かさないときも、その区画を同じ所に保つ——利用者が置いた位置を出した後でも、出す前でも。
  func testRevealingAVisibleRangeKeepsItsSectionInPlace() throws {
    for flushesFirst in [true, false] {
      let scene = try makeScene()
      scene.stack.placePosition(SIMD2(0, 1800))
      if flushesFirst { scene.stack.flush() }
      scene.b.surface.reveal(
        from: RowPosition(line: 3), to: RowPosition(line: 4), policy: .minimal,
        motion: .smooth(glide))
      scene.stack.flush()
      XCTAssertFalse(scene.stack.isGliding)
      XCTAssertEqual(scene.stack.position.y, 1800, accuracy: 0.001, "前提: 位置は動かない")
      scene.growMid()
      scene.stack.flush()
      XCTAssertEqual(try scene.top(of: "b"), 400, accuracy: 0.001, "先に出す: \(flushesFirst)")
    }
  }

  /// なめらかに送っている途中で、もう見えている別の区画の範囲を見せても、元の目的地へ着き、目的地の区画を保つ。
  func testRevealingAVisibleRangeWhileGlidingKeepsTheDestination() throws {
    let scene = try makeScene()
    scene.stack.placePosition(SIMD2(0, 1700))
    scene.stack.flush()
    scene.stack.scroll(toSection: "tail", motion: .smooth(Self.glide(30)))
    scene.stack.flush()
    scene.b.surface.reveal(
      from: RowPosition(line: 1), to: RowPosition(line: 2), policy: .minimal, motion: .smooth(glide)
    )
    scene.stack.flush()
    XCTAssertTrue(scene.stack.isGliding)
    XCTAssertEqual(scene.stack.anchorSection, "tail")
  }

  /// 利用者が操作した後（スクロール・押下・打鍵・⌘ の付いたキー・並びの外で受けた操作）は、見えている上端の区画を保つ。
  func testUserInputReturnsTheAnchorToTheFirstVisibleSection() throws {
    let operations: [(String, @MainActor (Scene) throws -> Void)] = [
      (
        "スクロール",
        {
          let event = try XCTUnwrap(
            CGEvent(
              scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1,
              wheel1: -1, wheel2: 0, wheel3: 0))
          $0.stack.place.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
        }
      ),
      (
        "押下",
        { [self] in
          try mouse($0.b, .leftMouseDown, at: CGPoint(x: 400, y: 50))
          try mouse($0.b, .leftMouseUp, at: CGPoint(x: 400, y: 50))
        }
      ),
      ("打鍵", { [self] in try key($0.b, String(UnicodeScalar(NSRightArrowFunctionKey)!)) }),
      (
        "⌘ の付いたキー",
        {
          let view = $0.stack.place.view
          let event = try XCTUnwrap(
            NSEvent.keyEvent(
              with: .keyDown, location: .zero, modifierFlags: .command,
              timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
              context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false,
              keyCode: 0))
          XCTAssertTrue(view.performKeyEquivalent(with: event), "前提: 面が処理する")
        }
      ),
      ("並びの外で受けた操作", { $0.stack.userDidInput() }),
    ]
    for (name, operate) in operations {
      let scene = try hostedScene()
      reveals[1].run(scene, .instant)
      scene.stack.flush()
      XCTAssertEqual(scene.stack.anchorSection, "b", "前提: \(name)")
      try operate(scene)
      scene.stack.flush()
      XCTAssertEqual(scene.stack.anchorSection, "gap", name)
      let top = try scene.top(of: "gap")
      scene.growMid()
      scene.stack.flush()
      XCTAssertEqual(try scene.top(of: "gap"), top, accuracy: 0.001, name)
    }
  }

  /// なめらかに送っている途中の、送りを止めない押下では、着いた後も見せた区画を保つ。
  func testAPressThatKeepsTheGlideKeepsTheRevealedSection() throws {
    let scene = try hostedScene()
    scene.stack.scroll(toSection: "tail", motion: .smooth(Self.glide(1.5)))
    scene.stack.flush()
    try mouse(scene.b, .leftMouseDown, at: CGPoint(x: 400, y: 50))
    try mouse(scene.b, .leftMouseUp, at: CGPoint(x: 400, y: 50))
    XCTAssertTrue(scene.stack.isGliding, "前提: 押下で送りは止まらない")
    scene.waitForLanding()
    scene.stack.flush()
    let top = try scene.top(of: "tail")
    scene.growMid()
    scene.stack.flush()
    XCTAssertEqual(try scene.top(of: "tail"), top, accuracy: 0.001)
  }

  /// 宛先の無い位置を置くか、見せた区画が列から消えれば、見えている上端の区画を保つ（同じ id の区画が列に戻っても）。
  func testAPlainPositionOrRemovalForgetsTheRevealedSection() throws {
    let placed = try makeScene()
    reveals[1].run(placed, .instant)
    placed.stack.flush()
    placed.b.surface.place(placed.b.surface.scrollPosition - SIMD2(0, 10))
    XCTAssertEqual(placed.stack.anchorSection, "gap", "出す前の位置も当てる")
    placed.stack.flush()
    XCTAssertEqual(placed.stack.anchorSection, "gap")

    let removed = try makeScene()
    removed.stack.scroll(toSection: "tail")
    XCTAssertEqual(removed.stack.anchorSection, "tail", "出す前の宛先も当てる")
    removed.stack.flush()
    removed.stack.setSections(removed.sections.dropLast(), layout: StackLayout())
    removed.stack.flush()
    removed.stack.setSections(removed.sections, layout: StackLayout())
    removed.stack.flush()
    XCTAssertEqual(removed.stack.anchorSection, "gap")
  }

  /// 並びを窓に載せ（窓は画面に出さない）、面 b をキーの行き先にして焦点を渡した場面。
  private func hostedScene() throws -> Scene {
    let scene = try makeScene()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = scene.stack.view
    window.makeFirstResponder(scene.stack.responder)
    scene.stack.place.updateFocus(true)
    scene.stack.place.reduceMotion = false
    scene.stack.keySurface = scene.b.surface
    scene.stack.flush()
    addTeardownBlock { @MainActor in window.contentView = nil }
    return scene
  }
}
