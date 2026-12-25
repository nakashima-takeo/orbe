import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func renderEntry(queriesRoot: URL) throws {
    let scene = try PrFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    try Self.pushRemovedLines(to: scene)
    let window = PointerWindow(
      contentRect: NSRect(origin: .zero, size: Self.entrySize), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.answersAsKey = true
    window.pointer = NSPoint(x: -100, y: -100)
    window.contentView = scene.pane
    scene.pane.layoutSubtreeIfNeeded()
    defer { window.contentView = nil }
    pumpMain(until: { scene.isReady }, "PR の中身と帯が揃う")
    let steps = EntrySteps(scene: scene, window: window)
    try renderInPlace(
      scene.pane, name: "editor_pr_comment_entry", dir: previewDir("flows"),
      appearances: [true, false],
      steps: [
        ("lines", steps.open), ("hover", steps.hover), ("drag", steps.drag),
        ("range_draft", steps.release), ("range_thread", steps.rangeThread),
        ("side_hover", steps.sideHover), ("wrapped_hover", steps.wrappedHover),
      ])
  }

  @MainActor
  private static func pushRemovedLines(to scene: PrFixtures.Scene) throws {
    try scene.push(
      EditorDiffFixtures.edited
        .replacingOccurrences(
          of: "coalesce: Bool = true)", with: "coalesce: Bool = true, qos: DispatchQoS = .utility)"
        )
        .replacingOccurrences(of: "queue.async {", with: "queue.async(qos: qos) {"),
      subject: "StateHooks: emit に優先度を渡す")
    try scene.push(
      """
      # agent hooks

      エージェントの状態の知らせを、畳んでから描画へ渡す。

      - 同じ種類の知らせは、最後の 1 つに畳む
      - 種類の違う知らせは、順序を保ったまま積む

      """, to: "README.md", subject: "README: 畳み方を箇条書きにする")
  }

  private static let entrySize = NSSize(width: 1100, height: 760)
}

@MainActor
private struct EntrySteps {
  let scene: PrFixtures.Scene
  let window: PointerWindow

  private var diff: EditorDiff? { scene.pane.diff }
  private var surface: MetalTextSurface? { diff?.newSurface as? MetalTextSurface }

  private func settle() {
    let scene = scene
    pumpMain(until: { scene.isDiffReady }, "PR の diff が揃う")
    for surface in scene.pane.diff?.shownSurfaces ?? [] {
      (surface as? MetalTextSurface)?.flush()
    }
  }

  private func rowPoint(_ surface: MetalTextSurface, row: Int, x: CGFloat) -> CGPoint {
    CGPoint(
      x: x,
      y: surface.topInset + CGFloat(surface.rows.y(ofLine: row) - surface.scrollPosition.y)
        + surface.config.lineHeight / 2)
  }

  private func insertedPoint(
    _ surface: MetalTextSurface, boundary: Int, line: Int, x: CGFloat
  ) -> CGPoint? {
    let rows = surface.rows
    guard
      let block = rows.contents.indices.first(where: { index in
        guard rows.boundaries[index] == boundary, case .lines = rows.contents[index] else {
          return false
        }
        return true
      })
    else { return nil }
    return CGPoint(
      x: x,
      y: surface.topInset + CGFloat(rows.top(ofBlock: block) - surface.scrollPosition.y)
        + (CGFloat(line) + 0.5) * surface.config.lineHeight)
  }

  private func mouse(_ type: NSEvent.EventType, at point: CGPoint) {
    guard let surface, let window = surface.placed.view.window,
      let event = NSEvent.mouseEvent(
        with: type, location: surface.placed.view.convert(point, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1)
    else { return XCTFail("前提: 面が窓にある") }
    switch type {
    case .leftMouseDown: surface.placed.view.mouseDown(with: event)
    case .leftMouseDragged: surface.placed.view.mouseDragged(with: event)
    default: surface.placed.view.mouseUp(with: event)
    }
  }

  private var column: CGFloat { Theme.Layout.editorPrMarkColumn / 2 }

  private func point(_ surface: MetalTextSurface, at point: CGPoint?) {
    window.pointer =
      point.map { surface.placed.view.convert($0, to: nil) } ?? NSPoint(x: -100, y: -100)
    surface.placed.view.refreshPointer()
  }

  func open() {
    scene.openDiff()
    settle()
  }

  func hover() {
    guard let surface else { return XCTFail("前提: 面がある") }
    point(surface, at: rowPoint(surface, row: 6, x: 300))
    settle()
  }

  func drag() {
    guard let surface, let start = insertedPoint(surface, boundary: 8, line: 0, x: column) else {
      return XCTFail("前提: 削除行がある")
    }
    point(surface, at: start)
    mouse(.leftMouseDown, at: start)
    let end = rowPoint(surface, row: 9, x: 200)
    window.pointer = surface.placed.view.convert(end, to: nil)
    mouse(.leftMouseDragged, at: end)
    settle()
  }

  func release() {
    guard let surface else { return XCTFail("前提: 面がある") }
    mouse(.leftMouseUp, at: rowPoint(surface, row: 9, x: 200))
    point(surface, at: nil)
    settle()
    XCTAssertNotNil(diff?.comments?.draft(at: range), "前提: 範囲の欄が開く")
  }

  private var range: DiffLineRange {
    DiffLineRange(
      start: DiffLine(version: .old, line: 8), end: DiffLine(version: .new, line: 9))
  }

  func rangeThread() {
    diff?.comments?.draft(at: range)?.zone(.pressed(PrCommentControl.cancel))
    surface?.scroll(to: RowPosition(line: 12))
    settle()
  }

  func sideHover() {
    scene.pane.sidebar.setOpen(false)
    let pane = scene.pane
    pumpMain(until: { pane.diff.map { $0.shownSurfaces.count == 2 } ?? false }, "並列になる")
    settle()
    guard let left = diff?.oldSurface as? MetalTextSurface else { return XCTFail("前提: 左の面") }
    left.scroll(to: RowPosition(line: 4))
    settle()
    point(left, at: rowPoint(left, row: 9, x: 300))
    settle()
  }

  func wrappedHover() {
    scene.pane.sidebar.setOpen(true)
    let pane = scene.pane
    pumpMain(until: { pane.diff.map { $0.shownSurfaces.count == 1 } ?? false }, "インラインになる")
    scene.openDiff("README.md")
    settle()
    guard let surface, let head = insertedPoint(surface, boundary: 2, line: 0, x: 300) else {
      return XCTFail("前提: 削除行がある")
    }
    XCTAssertNotNil(surface.rows.wrap(ofInserted: 0, inBlock: 0), "前提: 削除行は折り返す")
    point(surface, at: CGPoint(x: head.x, y: head.y + surface.config.lineHeight))
    settle()
    XCTAssertEqual(
      surface.leadingMarkHover?.line, .source(2), "前提: 削除行に ＋ が出る")
  }
}
