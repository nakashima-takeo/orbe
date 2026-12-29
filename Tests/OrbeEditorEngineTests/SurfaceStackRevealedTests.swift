import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceStackRevealedTests: EngineTestCase {
  private let glide = SurfaceStackRevealedTests.glide(0.24)

  static func glide(_ duration: Double) -> ScrollGlide {
    ScrollGlide(
      duration: duration, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
  }

  @MainActor
  struct Scene {
    let stack: MetalSurfaceStack
    let mid: BoxZone
    let b: Opened
    let inserted: BoxZone

    func top(of id: String) throws -> Double {
      let index = try XCTUnwrap(stack.index(of: AnyHashable(id)))
      let settled = stack.place.scroll.peek(at: CACurrentMediaTime() + 60).position.y
      return stack.geometry.top(index) - settled
    }

    func growMid() {
      mid.height += 150
      stack.redrawZone(mid)
    }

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
    let stack = makeSurfaceStack()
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

  private enum Growth: CaseIterable {
    case beforeFlush, whileGliding, atLanding, afterLanding
  }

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

  func testTheRevealedZoneFollowsGrowthAboveAndInsideItsSectionThroughoutTheGlide() throws {
    for growth in Growth.allCases {
      let scene = try makeScene()
      let (stack, surface) = (scene.stack, scene.b.surface)
      let earlier = BoxZone(height: 36)
      surface.setRows(
        SurfaceRows(insertions: [
          RowInsertion(line: 5, content: .zone(earlier)),
          RowInsertion(line: 5, content: .zone(scene.inserted)),
        ]))
      stack.updateSections(
        [StackSection(id: "tail", body: .picture(BoxZone(height: 800)))], layout: StackLayout())
      stack.flush()
      let motion = ScrollMotion.smooth(growth == .whileGliding ? Self.glide(30) : glide)
      surface.reveal(
        from: RowPosition(line: 4), to: RowPosition(line: 5), policy: .center, motion: motion)
      let destination = stack.shownPosition.y
      let offset = destination - (try XCTUnwrap(stack.top(of: surface)))
      XCTAssertLessThan(offset, 0, "前提として区画の上端が画面内にある")
      let block = try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(scene.inserted)))
      let expected = surface.rows.top(ofBlock: block) - offset
      surface.reveal(scene.inserted, from: 0, to: 60, policy: .minimal, motion: motion)
      XCTAssertEqual(stack.shownPosition.y, destination, accuracy: 0.001)
      XCTAssertTrue(stack.hasPendingGlide)
      if growth != .beforeFlush { stack.flush() }
      if growth == .whileGliding { XCTAssertTrue(stack.isGliding) }
      if growth == .atLanding || growth == .afterLanding { scene.waitForLanding() }
      if growth == .afterLanding { stack.flush() }

      scene.growMid()
      earlier.height += 71.5
      surface.redrawZone(earlier)
      stack.flush()
      XCTAssertEqual(
        try scene.top(of: "b") + surface.rows.top(ofBlock: block), expected, accuracy: 0.001,
        "\(growth) で区画の上と区画内の伸びを反映する")
      scene.inserted.height += 200
      surface.redrawZone(scene.inserted)
      earlier.height -= 90
      surface.redrawZone(earlier)
      stack.flush()
      XCTAssertEqual(
        try scene.top(of: "b") + surface.rows.top(ofBlock: block), expected, accuracy: 0.001,
        "\(growth) で先行する差し込みの伸縮だけを反映する")
    }
  }

  func testRevealingAVisibleRangeKeepsThePendingDestination() throws {
    let motion = ScrollMotion.smooth(Self.glide(30))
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

  func testUserInputBeforeFlushReleasesAnInstantRevealOfAVisibleRow() throws {
    let earlier = BoxZone(height: 36)
    let opened = try singleSurface([RowInsertion(line: 4, content: .zone(earlier))])
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(from: RowPosition(line: 8), to: RowPosition(line: 9), policy: .minimal)
    XCTAssertEqual(stack.shownPosition.y, 0)
    stack.userDidInput()
    stack.flush()

    earlier.height += 54
    surface.redrawZone(earlier)
    stack.flush()
    XCTAssertNil(stack.revealed)
    XCTAssertEqual(stack.position.y, 0)
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 0))
  }

  func testStoppingBeforeFlushKeepsTheAdjustedInstantPositionWithoutItsAnchor() throws {
    let opened = try singleSurface([])
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(from: RowPosition(line: 40), to: RowPosition(line: 41), policy: .center)
    let position = stack.shownPosition.y
    stack.adjustScroll(by: 18)
    stack.stopGlide()
    stack.flush()
    XCTAssertEqual(stack.position.y, position + 18, accuracy: 0.001)
    XCTAssertNil(stack.revealed)
  }

  func testUserInputReturnsTheAnchorToTheFirstVisibleSection() throws {
    for operation in events + commands + drops + inputMethodCalls {
      let name = operation.name
      let scene = try hostedScene()
      if operation.composing { compose(scene) }
      reveals[1].run(scene, .instant)
      scene.stack.flush()
      XCTAssertEqual(scene.stack.anchorSection, "b", "前提: \(name)")
      let recorder = UserInputRecorder()
      scene.stack.delegate = recorder
      try operation.run(scene)
      XCTAssertGreaterThan(recorder.count, 0, "\(name): 受け手へ知らせる")
      scene.stack.flush()
      XCTAssertEqual(scene.stack.anchorSection, "gap", name)
      let top = try scene.top(of: "gap")
      scene.growMid()
      scene.stack.flush()
      XCTAssertEqual(try scene.top(of: "gap"), top, accuracy: 0.001, name)
    }
  }

  func testIgnoredInputMethodCallsKeepTheRevealedSection() throws {
    let ignored = [
      Operation(name: "空の未確定の文字") { IMECall.mark("").send(to: $0.stack.place.view) },
      Operation(name: "空の文字の入力") { IMECall.insert("").send(to: $0.stack.place.view) },
      Operation(name: "変換中でないときの確定") { IMECall.unmark.send(to: $0.stack.place.view) },
      Operation(name: "載せる側が変換を終える間の入力", composing: true) {
        $0.b.surface.commitMarkedText()
      },
    ]
    for operation in ignored {
      let scene = try hostedScene()
      if operation.composing { compose(scene) }
      reveals[1].run(scene, .instant)
      scene.stack.flush()
      let recorder = UserInputRecorder()
      scene.stack.delegate = recorder
      try operation.run(scene)
      scene.stack.flush()
      XCTAssertEqual(recorder.count, 0, operation.name)
      XCTAssertEqual(scene.stack.anchorSection, "b", operation.name)
    }
  }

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

  func testUserInputReleasesAnInstantRevealThatReplacesAnActiveGlideBeforeFlush() throws {
    let earlier = BoxZone(height: 36)
    let opened = try singleSurface([RowInsertion(line: 4, content: .zone(earlier))])
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(
      from: RowPosition(line: 50), to: RowPosition(line: 51), policy: .center,
      motion: .smooth(Self.glide(30)))
    stack.flush()
    XCTAssertTrue(stack.isGliding)
    surface.reveal(from: RowPosition(line: 8), to: RowPosition(line: 9), policy: .center)
    XCTAssertEqual(stack.shownPosition.y, 9, accuracy: 0.001)
    stack.userDidInput()
    stack.flush()
    XCTAssertFalse(stack.isGliding)
    XCTAssertNil(stack.revealed)

    earlier.height += 54
    surface.redrawZone(earlier)
    stack.flush()
    XCTAssertEqual(stack.position.y, 9, accuracy: 0.001)
  }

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
