import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びの区画の種類と並びの操作——見出し（上端に留まる・押し出される・影）、絵だけの区画と見出しだけの区画、左右の面の区画と
/// 境、つまみ、載せる側への知らせ。並びは幅 800・高さ 200。
@MainActor
final class SurfaceStackSectionsTests: EngineTestCase {
  private let line = 18.0
  private let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
  private let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)

  private func lines(_ name: String, _ count: Int) -> String {
    (0..<count).map { "let \(name)\($0) = \($0)" }.joined(separator: "\n")
  }

  func makeStack(
    _ sections: (Opened, Opened) -> [StackSection], layout: StackLayout = StackLayout()
  ) throws -> Stacked {
    let a = try openForStack(lines("a", 30))
    let b = try openForStack(lines("b", 40))
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 200), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(sections(a, b), layout: layout)
    stack.flush()
    return Stacked(stack: stack, a: a, b: b)
  }

  private func place(_ stack: MetalSurfaceStack, y: Double) {
    stack.place.scroll.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, y)))
    for surface in stack.mounted { surface.refreshViewport() }
    stack.refreshSections()
  }

  private func isColor(_ shot: PixelShot, _ x: CGFloat, _ y: CGFloat, _ rgb: [Int]) -> Bool {
    zip(shot.rgb(x, y), rgb).allSatisfy { abs($0 - $1) <= 8 }
  }

  // MARK: - 見出し

  func testHeadersStickAndArePushedOutByTheNext() throws {
    let s = try makeStack { a, b in
      [
        StackSection(
          id: "a", header: .init(zone: BoxZone(height: 20, color: self.red), height: 20),
          body: .surface(a.surface)),
        StackSection(
          id: "b", header: .init(zone: BoxZone(height: 20, color: self.green), height: 20),
          body: .surface(b.surface)),
      ]
    }
    var shot = try s.stack.pixelShot()
    XCTAssertTrue(isColor(shot, 400, 10, [255, 0, 0]), "区画 a の見出しが上端に")
    XCTAssertTrue(shot.rowHasInk(20 + 9), "面の 1 行目は見出しの下から")
    XCTAssertEqual(s.a.surface.topInset, 20, "見出しの高さが面の上端の余白")

    place(s.stack, y: 100)
    shot = try s.stack.pixelShot()
    XCTAssertTrue(isColor(shot, 400, 10, [255, 0, 0]), "見えている先頭の区画の見出しが上端に留まる")

    let topB = 20 + 30 * line
    place(s.stack, y: topB - 10)
    shot = try s.stack.pixelShot()
    XCTAssertTrue(isColor(shot, 400, 5, [255, 0, 0]), "区画 a の見出しは区画 b の見出しに押し出される")
    XCTAssertTrue(isColor(shot, 400, 11, [0, 255, 0]), "区画 b の見出しは区画の上端に（押し出す見出しに影は落ちない）")
  }

  /// 最後の区画の見出しが下から入ってくるとき、見出しは区画の上端に描かれ（並びの下端の内へ引き上げない）、区画の上端より
  /// 上は見出しの色でない。当たりも、描いた所が見出しになる。
  func testTheLastHeaderEnteringFromTheBottomSitsAtItsSectionTop() throws {
    let s = try makeStack { a, b in
      [
        StackSection(id: "a", body: .surface(a.surface)),
        StackSection(
          id: "b", header: .init(zone: BoxZone(height: 20, color: self.green), height: 20),
          body: .surface(b.surface)),
      ]
    }
    place(s.stack, y: 30 * line - 190)
    let shot = try s.stack.pixelShot()
    XCTAssertTrue(isColor(shot, 400, 195, [0, 255, 0]), "見出しは区画の上端（下端から 10pt）から")
    XCTAssertFalse(isColor(shot, 400, 185, [0, 255, 0]), "区画の上端より上に見出しを描かない")
    guard case .header(1, _) = s.stack.hit(at: CGPoint(x: 400, y: 195)) else {
      return XCTFail("描いた所が見出しの当たり")
    }
    if case .header = s.stack.hit(at: CGPoint(x: 400, y: 185)) {
      XCTFail("区画の上端より上は見出しの当たりでない")
    }
  }

  func testPageDownKeepsTheLastVisibleLineBelowTheStuckHeader() throws {
    let s = try makeStack { a, _ in
      [
        StackSection(
          id: "a", header: .init(zone: BoxZone(height: 40, color: self.red), height: 40),
          body: .surface(a.surface))
      ]
    }
    let last = try XCTUnwrap(s.a.surface.viewport.lines.last?.upperBound)
    s.stack.place.view.scrollPageDown(nil)
    s.stack.flush()
    XCTAssertTrue(
      s.a.surface.viewport.lines.contains { $0.contains(last) }, "直前に見えていた最後の行が、まだ見えている")
  }

  func testShadowFallsBelowAStuckHeaderOrAlways() throws {
    let sections = { (shadow: StackHeaderShadow) in
      { (_: Opened, b: Opened) in
        [
          StackSection(
            id: "picture",
            header: .init(
              zone: BoxZone(height: 20, color: self.red), height: 20, shadow: shadow),
            body: .picture(BoxZone(height: 400, color: self.green))),
          StackSection(id: "b", body: .surface(b.surface)),
        ]
      }
    }
    let plain = try makeStack(sections(.whenStuck))
    var shot = try plain.stack.pixelShot()
    XCTAssertEqual(shot.rgb(400, 21)[1], shot.rgb(400, 40)[1], "留まっていない見出しの下に影は無い")
    place(plain.stack, y: 100)
    shot = try plain.stack.pixelShot()
    XCTAssertLessThan(shot.rgb(400, 21)[1], shot.rgb(400, 40)[1] - 20, "留まっている見出しの下に影")

    let always = try makeStack(sections(.always))
    shot = try always.stack.pixelShot()
    XCTAssertLessThan(shot.rgb(400, 21)[1], shot.rgb(400, 40)[1] - 20, "常に影を出す見出しは、留まっていなくても下に影")
  }

  func testLastSurfaceUnderAStickyHeaderReachesItsLastLine() throws {
    let s = try makeStack { a, _ in
      [
        StackSection(
          id: "a", header: .init(zone: BoxZone(height: 20, color: self.red), height: 20),
          body: .surface(a.surface))
      ]
    }
    let limits = s.stack.place.scroll.peek(at: CACurrentMediaTime()).limits
    XCTAssertEqual(limits.maximum.y, 29 * line, accuracy: 0.001, "最後の行を留まった見出しのすぐ下まで送れる")
  }

  // MARK: - 絵だけの区画と見出しだけの区画

  func testPictureSectionTakesThePictureHeight() throws {
    let zone = BoxZone(height: 40, color: red)
    let s = try makeStack { _, b in
      [
        StackSection(id: "picture", body: .picture(zone)),
        StackSection(
          id: "folded", header: .init(zone: BoxZone(height: 24, color: self.green), height: 24),
          body: .none),
        StackSection(id: "b", body: .surface(b.surface)),
      ]
    }
    XCTAssertEqual(zone.widths.last, 800, "絵は並びの幅で問う")
    XCTAssertEqual(s.b.surface.scrollPosition.y, -64, accuracy: 0.001, "絵の高さと見出しの高さの下に面")
    let shot = try s.stack.pixelShot()
    XCTAssertTrue(isColor(shot, 400, 20, [255, 0, 0]), "絵だけの区画の絵")
    XCTAssertTrue(isColor(shot, 400, 52, [0, 255, 0]), "見出しだけの区画の見出し")

    zone.height = 60
    s.stack.redrawZone(zone)
    s.stack.flush()
    XCTAssertEqual(s.b.surface.scrollPosition.y, -84, accuracy: 0.001, "問い直した絵の高さで区画を積み直す")
  }

  // MARK: - 左右の面

  func testPairPlacesTheRightSurfaceAfterTheDivider() throws {
    let s = try makeStack(
      { a, b in [StackSection(id: "pair", body: .pair(left: a.surface, right: b.surface))] },
      layout: StackLayout(leftWidth: 300))
    XCTAssertEqual(s.a.surface.size.width, 300, "左の面は配置の左の幅")
    XCTAssertEqual(s.b.surface.size.width, 499, "右の面は残りから境の線の幅を引いた幅")
    XCTAssertTrue(s.a.surface.partner === s.b.surface, "左右の面は互いの相手")
    let point = CGPoint(x: 600, y: 30)
    XCTAssertTrue(s.stack.surface(at: point) === s.b.surface)
    XCTAssertEqual(s.b.surface.local(point).x, 299, accuracy: 0.001, "右の面の座標は境の右から")
    XCTAssertTrue(s.stack.surface(at: CGPoint(x: 100, y: 30)) === s.a.surface)
    let shot = try s.stack.pixelShot()
    let ink = { (x: Range<Int>) in x.contains { shot.hasInk(CGFloat($0), 9) } }
    XCTAssertTrue(ink(0..<300), "左の面の 1 行目")
    XCTAssertTrue(ink(301..<800), "右の面の 1 行目は境の右に")
    XCTAssertNotEqual(shot.rgb(300.5, 100), shot.rgb(303, 100), "左右の面の間に境の線")

    s.stack.setSections([], layout: StackLayout())
    XCTAssertNil(s.a.surface.partner, "外した面は相手の関係を解く")
  }

  func testDividerDragAndDoubleClickAreReported() throws {
    let s = try makeStack(
      { a, b in [StackSection(id: "pair", body: .pair(left: a.surface, right: b.surface))] },
      layout: StackLayout(leftWidth: 300))
    let delegate = StackDelegateRecorder()
    s.stack.delegate = delegate
    XCTAssertTrue(s.stack.mouseDown(mouseEvent(clickCount: 1), at: CGPoint(x: 302, y: 50)))
    XCTAssertTrue(s.stack.mouseDragged(to: CGPoint(x: 402, y: 60)))
    XCTAssertTrue(s.stack.mouseUp(at: CGPoint(x: 402, y: 60)))
    XCTAssertEqual(delegate.lefts, [400], "押した点と左の面の右端との距離を保った左の幅")
    XCTAssertEqual(s.stack.cursor(at: CGPoint(x: 297, y: 50)), .resizeLeftRight, "境の当たりは線の左右に広い")
    XCTAssertTrue(s.stack.mouseDown(mouseEvent(clickCount: 2), at: CGPoint(x: 300, y: 50)))
    _ = s.stack.mouseUp(at: CGPoint(x: 300, y: 50))
    XCTAssertEqual(delegate.doubleClicks, 1)
  }

  func testDividerHighlightShowsWhileHoveredOrDragged() throws {
    let divider = StackLayout.Divider(
      highlight: StackLayout.DividerHighlight(color: red, width: 3))
    let s = try makeStack(
      { a, b in [StackSection(id: "pair", body: .pair(left: a.surface, right: b.surface))] },
      layout: StackLayout(leftWidth: 300, divider: divider))
    let highlighted = { () throws -> Bool in
      s.stack.flush()
      return self.isColor(try s.stack.pixelShot(), 300.5, 100, [255, 0, 0])
    }
    XCTAssertFalse(try highlighted(), "ポインタが無ければ強調しない")
    s.stack.hover(at: CGPoint(x: 297, y: 50))
    XCTAssertTrue(try highlighted(), "当たりにポインタが載っている間は、境の線の中央に強調の色")
    s.stack.hover(at: CGPoint(x: 200, y: 50))
    XCTAssertFalse(try highlighted(), "当たりの外へ出れば消える")
    XCTAssertTrue(s.stack.mouseDown(mouseEvent(clickCount: 1), at: CGPoint(x: 300, y: 50)))
    XCTAssertTrue(s.stack.mouseDragged(to: CGPoint(x: 200, y: 50)))
    XCTAssertTrue(try highlighted(), "引いている間は、ポインタが当たりの外でも強調する")
    XCTAssertTrue(s.stack.mouseUp(at: CGPoint(x: 200, y: 50)))
    XCTAssertFalse(try highlighted(), "離せば消える")

    s.stack.setSections(
      [StackSection(id: "pair", body: .pair(left: s.a.surface, right: s.b.surface))],
      layout: StackLayout(leftWidth: 300))
    s.stack.hover(at: CGPoint(x: 300, y: 50))
    XCTAssertFalse(try highlighted(), "強調を渡さない配置では出さない")
  }

  // MARK: - つまみと知らせ

  func testThumbDragMovesTheStack() throws {
    let s = try makeStack { a, b in
      [
        StackSection(id: "a", body: .surface(a.surface)),
        StackSection(id: "b", body: .surface(b.surface)),
      ]
    }
    let thumb = try XCTUnwrap(s.stack.thumb(.vertical)).rect
    XCTAssertEqual(thumb.maxX, 800, "つまみは右端")
    let start = CGPoint(x: thumb.midX, y: thumb.midY)
    XCTAssertTrue(s.stack.mouseDown(mouseEvent(clickCount: 1), at: start))
    XCTAssertTrue(s.stack.mouseDragged(to: CGPoint(x: start.x, y: start.y + 20)))
    s.stack.flush()
    XCTAssertGreaterThan(s.stack.position.y, 100, "つまみを引くと並びが動く")
    XCTAssertTrue(s.stack.mouseUp(at: start))
  }

  func testScrollToSectionAndVisibleSectionsAreReported() throws {
    let s = try makeStack { a, b in
      [
        StackSection(id: "a", body: .surface(a.surface)),
        StackSection(id: "gap", body: .space(estimatedHeight: 50)),
        StackSection(id: "b", body: .surface(b.surface)),
      ]
    }
    let delegate = StackDelegateRecorder()
    s.stack.delegate = delegate
    XCTAssertEqual(s.stack.visibleSections, ["a"])
    XCTAssertEqual(s.stack.nearbySections, ["a"], "見えている高さ 1 枚ぶん下（400 まで）は区画 a の中")
    s.stack.scroll(toSection: "b")
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, 30 * line + 50, accuracy: 0.001, "区画の頭が上端に")
    XCTAssertEqual(s.stack.visibleSections, ["b"])
    XCTAssertEqual(s.stack.nearbySections, ["a", "gap", "b"].map(AnyHashable.init))
    XCTAssertEqual(delegate.sectionChanges, 1, "見えている区画が変わったら 1 回知らせる")
  }

  func testKeySurfaceChangeIsReported() throws {
    let s = try makeStack { a, b in
      [
        StackSection(id: "a", body: .surface(a.surface)),
        StackSection(id: "b", body: .surface(b.surface)),
      ]
    }
    let delegate = StackDelegateRecorder()
    s.stack.delegate = delegate
    s.stack.keySurface = s.b.surface
    s.stack.keySurface = s.b.surface
    XCTAssertEqual(delegate.keyChanges, 1)
    s.stack.setSections([StackSection(id: "a", body: .surface(s.a.surface))], layout: StackLayout())
    XCTAssertNil(s.stack.keySurface, "行き先の面が外れたら行き先は無い")
    XCTAssertEqual(delegate.keyChanges, 2)
  }

  func testHeaderButtonPressReachesTheZone() throws {
    let header = ButtonZone()
    let s = try makeStack { a, _ in
      [StackSection(id: "a", header: .init(zone: header, height: 20), body: .surface(a.surface))]
    }
    let point = CGPoint(x: 10, y: 10)
    s.stack.hover(at: point)
    XCTAssertTrue(s.stack.mouseDown(mouseEvent(clickCount: 1), at: point))
    XCTAssertTrue(s.stack.mouseUp(at: point))
    s.stack.hover(at: nil)
    XCTAssertEqual(header.events, ["entered", "pressed", "exited"])
    XCTAssertFalse(
      s.stack.mouseDown(mouseEvent(clickCount: 1), at: CGPoint(x: 100, y: 40)), "面の上は面が受ける")
  }

  func mouseEvent(clickCount: Int) -> NSEvent {
    NSEvent.mouseEvent(
      with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1)!
  }
}

/// 並びの知らせを数える。
@MainActor
private final class StackDelegateRecorder: SurfaceStackDelegate {
  private(set) var sectionChanges = 0
  private(set) var keyChanges = 0
  private(set) var lefts: [CGFloat] = []
  private(set) var doubleClicks = 0

  func stackDidChangeSections(_ stack: any SurfaceStack) { sectionChanges += 1 }
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) { keyChanges += 1 }
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) { lefts.append(left) }
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) { doubleClicks += 1 }
}

/// 左端に押せる場所 1 つの見出し（高さ 20）。出来事を名前で残す。
@MainActor
private final class ButtonZone: SurfaceZone {
  private(set) var events: [String] = []

  func picture(width: CGFloat) -> ZonePicture {
    ZonePicture.single(
      height: 20,
      elements: [.button(ZoneButton(id: "fold", frame: CGRect(x: 0, y: 0, width: 40, height: 20)))])
  }

  func zone(_ event: ZoneEvent) {
    switch event {
    case .entered: events.append("entered")
    case .exited: events.append("exited")
    case .pressed: events.append("pressed")
    }
  }
}
