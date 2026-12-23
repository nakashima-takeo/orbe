import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 見せた区画（見せる操作の宛先の区画）を、利用者が操作するまで画面の同じ所に保つ。並びは、高さ 100 の先頭の絵・高さ 2000 の
/// 空き・高さ 100 の途中の絵・10 行の面（6 行目の前に高さ 60 の絵の差し込み。上端 2200、高さ 240）・高さ 100 の末尾の絵で、
/// 見えている高さは 600。どの宛先を見せても、見えている上端の区画は空きで、伸ばすのはその空きと宛先の間に在る途中の絵。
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

    /// 区画 `id` の上端の、画面の上端からの位置（なめらかな送りでは着いた後の位置）。
    func top(of id: String) throws -> Double {
      let index = try XCTUnwrap(stack.index(of: AnyHashable(id)))
      let settled = stack.place.scroll.peek(at: CACurrentMediaTime() + 60).position.y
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
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(BoxZone(height: 100))),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "b", body: .surface(b.surface)),
        StackSection(id: "tail", body: .picture(BoxZone(height: 100))),
      ], layout: StackLayout())
    stack.flush()
    return Scene(stack: stack, mid: mid, b: b, inserted: inserted)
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

  /// 上の区画が伸びるのが、位置を出す前・送る途中・送り終わりを扱うのと同じ出す 1 回・着いた後のどれであっても、
  /// 見せた区画は、伸びなかったときと同じ所に見える。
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

  /// 範囲がもう見えていて位置を動かさないときも、その区画を同じ所に保つ。
  func testRevealingAVisibleRangeKeepsItsSectionInPlace() throws {
    let scene = try makeScene()
    scene.stack.placePosition(SIMD2(0, 1800))
    scene.stack.flush()
    let before = try scene.top(of: "b")
    scene.b.surface.reveal(
      from: RowPosition(line: 3), to: RowPosition(line: 4), policy: .minimal, motion: .smooth(glide)
    )
    scene.stack.flush()
    XCTAssertEqual(try scene.top(of: "b"), before, accuracy: 0.001, "前提: 位置は動かない")
    scene.growMid()
    scene.stack.flush()
    XCTAssertEqual(try scene.top(of: "b"), before, accuracy: 0.001)
  }

  /// 範囲を中央に見せた直後に、もう見えている同じ区画の範囲を見せても、送り方も着く所も替わらない——着く所を並びの端で切り詰めて
  /// いても、出す前に下の区画が伸びれば、先に見せた範囲が中央に着く（「表示」は、スレッドの行とコメントを続けて見せる）。
  func testRevealingAVisibleRangeKeepsThePendingDestination() throws {
    let motion = ScrollMotion.smooth(Self.glide(30))
    // 面の上端から行 7 の中央まで（上に高さ 60 の絵の差し込みがある）。
    let middle = 60 + 7.5 * 18.0
    for reduceMotion in [false, true] {
      let scene = try makeScene()
      scene.stack.place.reduceMotion = reduceMotion
      scene.b.surface.reveal(
        from: RowPosition(line: 7), to: RowPosition(line: 8), policy: .center, motion: motion)
      XCTAssertEqual(scene.stack.shownPosition.y, 1940, accuracy: 0.001, "前提: 並びの端で切り詰める")
      scene.b.surface.reveal(scene.inserted, from: 0, to: 60, policy: .minimal, motion: motion)
      scene.stack.updateSections(
        [StackSection(id: "tail", body: .picture(BoxZone(height: 800)))], layout: StackLayout())
      scene.stack.flush()
      XCTAssertEqual(scene.stack.isGliding, !reduceMotion, "視差効果を減らす \(reduceMotion)")
      XCTAssertEqual(
        try scene.top(of: "b") + middle, 300, accuracy: 0.001, "視差効果を減らす \(reduceMotion)")
    }
  }

  /// 利用者が操作した後（スクロール・押下・右クリック・打鍵・面が処理する ⌘ の付いたキー・メインメニューから届くコマンド・並びの
  /// 外で受けた操作）は、見えている上端の区画を保つ。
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
      (
        "右クリック",
        {
          let view = $0.stack.place.view
          let event = try XCTUnwrap(
            NSEvent.mouseEvent(
              with: .rightMouseDown, location: view.convert(CGPoint(x: 400, y: 50), to: nil),
              modifierFlags: [], timestamp: CACurrentMediaTime(),
              windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
              clickCount: 1, pressure: 1))
          _ = view.menu(for: event)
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
    for (name, operate) in operations + menuCommands {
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

  /// メインメニューの編集の項目（⌘X など、キーで選んでも同じ）が、焦点の面へ送るコマンド。
  private var menuCommands: [(String, @MainActor (Scene) throws -> Void)] {
    let commands: [(String, Selector)] = [
      ("カット", #selector(NSText.cut(_:))), ("コピー", #selector(NSText.copy(_:))),
      ("ペースト", #selector(NSText.paste(_:))), ("取り消す", Selector(("undo:"))),
      ("やり直す", Selector(("redo:"))), ("すべてを選択", #selector(NSResponder.selectAll(_:))),
    ]
    return commands.map { name, command in
      (name, { XCTAssertTrue($0.stack.place.view.tryToPerform(command, with: nil), "前提: 面が受ける") })
    }
  }

  /// なめらかに送る途中で、送りを止めない押下があった後も、見せた区画の、着く所での位置を保つ。
  func testAPressThatKeepsTheGlideKeepsTheRevealedSection() throws {
    let scene = try hostedScene()
    scene.stack.scroll(toSection: "tail", motion: .smooth(Self.glide(30)))
    scene.stack.flush()
    let top = try scene.top(of: "tail")
    try mouse(scene.b, .leftMouseDown, at: CGPoint(x: 400, y: 50))
    try mouse(scene.b, .leftMouseUp, at: CGPoint(x: 400, y: 50))
    XCTAssertTrue(scene.stack.isGliding, "前提: 押下で送りは止まらない")
    scene.growMid()
    scene.stack.flush()
    XCTAssertEqual(try scene.top(of: "tail"), top, accuracy: 0.001)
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
    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    board.declareTypes([.string], owner: nil)
    board.setString("x", forType: .string)
    scene.stack.place.view.pasteboard = board
    addTeardownBlock { @MainActor in
      window.contentView = nil
      board.releaseGlobally()
    }
    return scene
  }
}
