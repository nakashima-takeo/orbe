import AppKit
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `SurfaceView` ＋実 libghostty を通した `mouseDown` / `mouseDragged` / `mouseUp` の実配線を守る:
/// 3pt 以内 `⌘⌥` クリックの強制外部起動、経路 1〜3（10pt ドラッグ・`mouseDragged` なし 10pt 離れ・
/// 無修飾押下→`⌘⌥` 解放）でのリンク非発火および生 `⌘⌥` 矩形選択送出、対照の通常 `⌘` クリック内蔵遷移。
extension SurfaceMouseHandoffTests {
  private struct LinkSurfaceFixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let surface: SurfaceView
  }

  private struct SelectionDragSpec {
    let startRow: Int
    let downFlags: NSEvent.ModifierFlags
    let withDrag: Bool
    let upFlags: NSEvent.ModifierFlags
  }

  @MainActor
  func testRealSurfaceMouseClickAndDragWiringForForceExternalAndRawOptionPaths() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/link-target-01234567890123456789": "<!doctype html><title>Link</title><p>ok</p>"
    ])
    defer { server.stop() }
    let linkURL = server.url(for: "/link-target-01234567890123456789")

    let fixture = try makeLinkAndSelectionSurface(url: linkURL)
    let (window, wc, surface) = (fixture.window, fixture.controller, fixture.surface)
    let fake = try XCTUnwrap(wc.browserSession.services as? BrowserToolsServicesFake)

    // 1. 陽性: 3pt 以内（0.25pt 微小手ブレ）の ⌘⌥ クリックで強制外部起動が実発火する。
    let pClick = cellCenter(in: surface, col: 4, row: 0)
    let pJitter = NSPoint(x: pClick.x + 0.25, y: pClick.y)
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: pClick, flags: [.command, .option], in: window))
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: pClick, flags: [.command, .option], in: window))
    surface.mouseDragged(
      with: try makeMouseEvent(
        .leftMouseDragged, at: pJitter, flags: [.command, .option], in: window))
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: pJitter, flags: [.command, .option], in: window))
    pumpMain(
      until: { fake.openedExternalURLs == [linkURL] }, timeout: 5,
      "実 SurfaceView の 3pt 以内 ⌘⌥ クリックで強制外部起動が発火する")
    XCTAssertEqual(wc.browserMode, .closed)

    // 2. 陰性: リンク行上の経路 1〜3 で外部・内蔵とも起動しない。
    try assertLinkRowNonFirePaths(surface: surface, in: window)
    XCTAssertTrue(
      holds(for: 0.2) { fake.openedExternalURLs == [linkURL] && wc.browserMode == .closed },
      "経路 1〜3 はリンク起動を発火しない")

    // 3. 経路 1〜3 の生 ⌘⌥ 送出実配線: 2 行ドラッグで libghostty が矩形選択になる（⌘ 単独対照は通常行選択）。
    try assertThreePathsPreserveRawOptionRectangularSelection(surface: surface, in: window)

    // 4. 対照の陽性: 通常 ⌘ クリックは内蔵ブラウザへ開く（リンク認識・座標妥当性の裏付け）。
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    let pNormal = cellCenter(in: surface, col: 18, row: 0)
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: pNormal, flags: [.command], in: window))
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: pNormal, flags: [.command], in: window))
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: pNormal, flags: [.command], in: window))
    pumpMain(
      until: { finishes >= 1 && wc.browserMode == .sheet }, timeout: 5,
      "通常 ⌘ クリックは内蔵ブラウザで開く")
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, linkURL)
    XCTAssertEqual(fake.openedExternalURLs, [linkURL], "通常 ⌘ クリックは外部ブラウザへ漏らさない")
  }

  // MARK: - 補助

  @MainActor
  private func makeLinkAndSelectionSurface(url: URL) throws -> LinkSurfaceFixture {
    let (window, wc) = try makeController(caseName: "surface-link-wiring")
    window.setContentSize(NSSize(width: 1000, height: 640))
    window.isKey = true
    window.contentView?.layoutSubtreeIfNeeded()
    let scriptURL = TestScratch.caseDir.appendingPathComponent("link-display.py")
    let script = """
      import select, sys
      url = sys.argv[1]
      pair = ["AAAA1111111111111111TAIL1", "HEAD2222222222222222BBBB"]
      lines = [url, url] + pair * 6
      sys.stdout.write("\\x1b[H\\x1b[2J\\x1b[3J" + "\\r\\n".join(lines) + "\\r\\n")
      sys.stdout.flush()
      select.select([0], [], [], 30)
      """
    try script.write(to: scriptURL, atomically: true, encoding: .utf8)
    let tabId = try wc.controlSpawn(
      workspaceId: nil, cwd: nil,
      command: "/usr/bin/python3 \(scriptURL.path) \(url.absoluteString)"
    ).get()
    let tab = try XCTUnwrap(wc.controlResolveTab(tabId))
    let surface = tab.surface!
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(window.makeFirstResponder(surface))
    pumpMain(
      until: {
        surface.controlReadText(scrollback: false)?.contains("HEAD2222222222222222BBBB") == true
          && surface.cellSize.height > 0
      }, timeout: 5, "端末画面へリンクと選択用テキストおよびセル寸法が反映される")
    return LinkSurfaceFixture(window: window, controller: wc, surface: surface)
  }

  @MainActor
  private func assertLinkRowNonFirePaths(surface: SurfaceView, in window: OrbeWindowFake) throws {
    // 経路 1: 10pt ドラッグ解放（リンク行 0・別セル）。
    let p1 = cellCenter(in: surface, col: 8, row: 0)
    let p1Far = NSPoint(x: p1.x + 12, y: p1.y)
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: p1, flags: [.command, .option], in: window))
    surface.mouseDragged(
      with: try makeMouseEvent(
        .leftMouseDragged, at: p1Far, flags: [.command, .option], in: window))
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: p1Far, flags: [.command, .option], in: window))

    // 経路 2: mouseDragged なしの 10pt 離れ解放（リンク行 1）。
    let p2 = cellCenter(in: surface, col: 4, row: 1)
    let p2Far = NSPoint(x: p2.x + 12, y: p2.y)
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: p2, flags: [.command, .option], in: window))
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: p2Far, flags: [.command, .option], in: window))

    // 経路 3: 無修飾押下→⌘⌥ 解放（リンク行 1・別セル）。
    let p3 = cellCenter(in: surface, col: 14, row: 1)
    surface.mouseDown(with: try makeMouseEvent(.leftMouseDown, at: p3, flags: [], in: window))
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: p3, flags: [.command, .option], in: window))
  }

  @MainActor
  private func assertThreePathsPreserveRawOptionRectangularSelection(
    surface: SurfaceView, in window: OrbeWindowFake
  ) throws {
    // 対照: ⌘ 単独ドラッグ（⌥ なし）は通常行選択になり行末 TAIL1・次行頭 HEAD を含む。
    let stream = try dragAndReadSelection(
      surface: surface,
      spec: SelectionDragSpec(
        startRow: 2, downFlags: [.command], withDrag: true, upFlags: [.command]),
      in: window)
    XCTAssertTrue(
      stream.afterUp.contains("TAIL1") && stream.afterUp.contains("HEAD"),
      "前提: ⌥ 無しドラッグは通常行選択になる: \(stream.afterUp)")

    // 経路 1: ⌘⌥ 押下 → 3pt 超 mouseDragged → mouseUp は mouseDragged 時点から生 ⌘⌥ で矩形選択になる。
    let path1 = try dragAndReadSelection(
      surface: surface,
      spec: SelectionDragSpec(
        startRow: 4, downFlags: [.command, .option], withDrag: true, upFlags: [.command, .option]),
      in: window)
    assertRectangularSelection(path1.afterDrag, label: "経路 1（mouseDragged 時点）")
    assertRectangularSelection(path1.afterUp, label: "経路 1（mouseUp 時点）")

    // 経路 2: mouseDragged なしで 3pt 超離れた位置へ ⌘⌥ mouseUp しても生 ⌘⌥ で矩形選択になる。
    let path2 = try dragAndReadSelection(
      surface: surface,
      spec: SelectionDragSpec(
        startRow: 6, downFlags: [.command, .option], withDrag: false, upFlags: [.command, .option]),
      in: window)
    assertRectangularSelection(path2.afterUp, label: "経路 2（mouseDragged なし 3pt 超 mouseUp）")

    // 経路 3: 無修飾押下 → 押下中に ⌘⌥ を足して mouseUp しても生 ⌘⌥ で矩形選択になる。
    let path3 = try dragAndReadSelection(
      surface: surface,
      spec: SelectionDragSpec(
        startRow: 8, downFlags: [], withDrag: false, upFlags: [.command, .option]),
      in: window)
    assertRectangularSelection(path3.afterUp, label: "経路 3（無修飾押下→⌘⌥ 解放）")
  }

  @MainActor
  private func dragAndReadSelection(
    surface: SurfaceView, spec: SelectionDragSpec, in window: OrbeWindowFake
  ) throws -> (afterDrag: String, afterUp: String) {
    let p1 = cellCenter(in: surface, col: 5, row: spec.startRow)
    let p2 = cellCenter(in: surface, col: 12, row: spec.startRow + 1)
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: p1, flags: spec.downFlags, in: window))
    var afterDrag = ""
    if spec.withDrag {
      surface.mouseDragged(
        with: try makeMouseEvent(.leftMouseDragged, at: p2, flags: spec.upFlags, in: window))
      afterDrag = readSelection(in: surface)
    }
    surface.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: p2, flags: spec.upFlags, in: window))
    return (afterDrag, readSelection(in: surface))
  }

  private func assertRectangularSelection(_ text: String, label: String) {
    XCTAssertTrue(text.contains("111") && text.contains("222"), "\(label): 選択テキストが空でない: \(text)")
    XCTAssertFalse(
      text.contains("TAIL1") || text.contains("HEAD"),
      "\(label): 生の ⌘⌥ 修飾が libghostty へ届き矩形選択になる: \(text)")
  }

  @MainActor
  private func cellCenter(in surface: SurfaceView, col: Int, row: Int) -> NSPoint {
    let local = NSPoint(
      x: surface.cellSize.width * (CGFloat(col) + 0.5),
      y: surface.bounds.maxY - surface.cellSize.height * (CGFloat(row) + 0.5))
    return surface.convert(local, to: nil)
  }

  @MainActor
  private func readSelection(in surface: SurfaceView) -> String {
    guard let ptr = surface.surfacePtr else { return "" }
    var out = ghostty_text_s()
    guard ghostty_surface_read_selection(ptr, &out) else { return "" }
    defer { ghostty_surface_free_text(ptr, &out) }
    guard let p = out.text, out.text_len > 0 else { return "" }
    return String(
      bytes: UnsafeRawBufferPointer(start: p, count: Int(out.text_len)), encoding: .utf8) ?? ""
  }

  struct ForcedExitTarget {
    let surface: SurfaceView
    let ptr: ghostty_surface_t
    let point: NSPoint
    let otherCell: NSPoint
    let window: OrbeWindowFake
  }

  @MainActor
  func assertForcedExitRelease(
    _ target: ForcedExitTarget, buttons: Int, label: String,
    trigger: () -> Void, restore: () -> Void
  ) throws {
    let surface = target.surface
    surface.pressedMouseButtons = { buttons }
    target.window.isKey = false
    surface.mouseDown(
      with: try makeMouseEvent(
        .leftMouseDown, at: target.point, flags: [.command, .option], in: target.window))
    trigger()
    XCTAssertFalse(surface.isLeftMouseDown)
    XCTAssertFalse(
      surface.hasUnreleasedGhosttyLeftPress, "\(label) で物理押下状態(\(buttons))によらず左押下を解放")
    XCTAssertNil(surface.leftMouseDownPoint)
    XCTAssertFalse(surface.leftMouseDownForceExternal)
    XCTAssertNil(surface.lastSentMouseMods)
    XCTAssertFalse(surface.hasPointerInViewport)
    restore()
    surface.pressedMouseButtons = { 0 }
    target.window.isKey = true
    surface.mouseMoved(
      with: try makeMouseEvent(
        .mouseMoved, at: target.otherCell, flags: [.command], in: target.window))
    XCTAssertFalse(ghostty_surface_has_selection(target.ptr), "\(label) 離脱後の移動で選択が発生しない")
  }
}
