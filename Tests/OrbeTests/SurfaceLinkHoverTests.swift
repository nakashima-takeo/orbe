import AppKit
import Carbon.HIToolbox
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SurfaceLinkHoverTests: OrbeTestCase {
  func testMouseOverLinkDecodesSafelyAndGuardsGenerationAndLivePreconditions() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center

    var bytes = Array("https://evil.example/a\0b".utf8) + [0xFF, 0xFE]
    XCTAssertTrue(dispatchMouseOverLink(bytes: &bytes, mutateAfter: 0x41, surface: ptr))
    nextTurn()
    XCTAssertEqual(
      visibleHoverText(surface), "https://evil.example/a\\u{0000}b\u{FFFD}\u{FFFD}",
      "同期コピー後に元バッファが上書きされても埋込 NUL と不正 UTF-8 の代替文字を保持して表示する")
    XCTAssertTrue(
      window.contentView?.hitTest(center) === surface,
      "ホバー表示中でも端末の ownsPointer / hitTest 契約を維持する")

    XCTAssertTrue(dispatchEmptyMouseOverLink(surface: ptr))
    nextTurn()
    XCTAssertNil(visibleHoverText(surface))

    XCTAssertTrue(dispatchMouseOverLink("https://example.com/live", surface: ptr))
    nextTurn()
    XCTAssertEqual(
      visibleHoverText(surface), "https://example.com/live",
      "対の陽性: clearHoveredLink を挟まなければ nextTurn() 時点で反映される")

    XCTAssertTrue(dispatchMouseOverLink("https://example.com/stale", surface: ptr))
    surface.clearHoveredLink()
    nextTurn()
    XCTAssertNil(visibleHoverText(surface), "クリア前に積まれた古い通知は世代不一致で復活しない")

    window.isKey = false
    XCTAssertTrue(dispatchMouseOverLink("https://example.com/nonkey", surface: ptr))
    nextTurn()
    XCTAssertNil(visibleHoverText(surface), "非アクティブ窓では表示しない")
    window.isKey = true

    surface.isHidden = true
    XCTAssertTrue(dispatchMouseOverLink("https://example.com/hidden", surface: ptr))
    nextTurn()
    XCTAssertNil(visibleHoverText(surface), "非表示の端末では表示しない")
    surface.isHidden = false

    let cover = NSView(frame: fx.controller.faces(of: fx.tab.group).view.bounds)
    fx.controller.faces(of: fx.tab.group).view.addSubview(cover)
    XCTAssertTrue(dispatchMouseOverLink("https://example.com/covered", surface: ptr))
    nextTurn()
    XCTAssertNil(visibleHoverText(surface), "前面ビューに遮蔽されているときは表示しない")
    cover.removeFromSuperview()

    XCTAssertTrue(dispatchMouseOverLink("https://example.com/restored", surface: ptr))
    nextTurn()
    XCTAssertEqual(visibleHoverText(surface), "https://example.com/restored")
  }

  func testHoverClearsOnPointerExitCommandReleaseAndViewportScroll() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let mid = surfacePoint(surface, x: 200, y: 200)
    let lowerLeft = surfacePoint(surface, x: 80, y: 20)
    window.pointer = mid

    try showHover("https://github.com/nakashima-takeo/orbe/pull/608", on: surface, ptr: ptr)
    window.pointer = lowerLeft
    surface.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: lowerLeft, flags: [], in: window))
    XCTAssertEqual(surface.linkHover?.model.corner, .bottomRight, "左下帯進入で右下へ退避する")

    let cover = NSView(frame: NSRect(x: 400, y: 0, width: 400, height: 500))
    fx.controller.faces(of: fx.tab.group).view.addSubview(cover)
    let coveredPoint = cover.convert(NSPoint(x: 100, y: 100), to: nil)
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: coveredPoint, flags: [], in: window))
    XCTAssertNil(visibleHoverText(surface), "前面ビュー上への mouseMoved で消える")
    cover.removeFromSuperview()

    window.pointer = mid
    try showHover("https://example.com/exit", on: surface, ptr: ptr)
    surface.mouseExited(with: try makeExitEvent(at: mid, in: window))
    XCTAssertNil(visibleHoverText(surface), "mouseExited で消える")

    try showHover("https://example.com/cmd", on: surface, ptr: ptr)
    surface.flagsChanged(
      with: try makeFlagsChanged(keyCode: UInt16(kVK_Shift), flags: [.command, .shift], in: window))
    XCTAssertNotNil(visibleHoverText(surface), "⌘ 保持中の他修飾変化では消えない")
    surface.flagsChanged(
      with: try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [], in: window))
    XCTAssertNil(visibleHoverText(surface), "端末フォーカス時の ⌘ 解放で消える")

    surface.showSearch()
    flush(window)
    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertFalse(window.firstResponder === surface, "前提: 端末は非 firstResponder")
    try showHover("https://example.com/non-responder", on: surface, ptr: ptr)
    window.sendEvent(
      try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [], in: window))
    XCTAssertNil(visibleHoverText(surface), "非 firstResponder でも静止 ⌘ 解放で張り付かず消える")
    surface.searchBar?.onClose?()

    try showHover("https://example.com/scroll", on: surface, ptr: ptr)
    surface.scrollWheel(with: try makeScrollEvent(dy: 0))
    XCTAssertNotNil(visibleHoverText(surface), "ゼロ delta の scrollWheel では消えない")
    surface.scrollWheel(with: try makeScrollEvent(dy: -2))
    XCTAssertNil(visibleHoverText(surface), "非ゼロ delta の scrollWheel で消える")

    try showHover("https://example.com/row", on: surface, ptr: ptr)
    surface.scrollToRow(0)
    XCTAssertNil(visibleHoverText(surface), "scrollToRow で消える")

    surface.updateScrollbar(ScrollbarState(total: 200, offset: 50, len: 40))
    try showHover("https://example.com/sb", on: surface, ptr: ptr)
    surface.updateScrollbar(ScrollbarState(total: 240, offset: 50, len: 40))
    XCTAssertNotNil(visibleHoverText(surface), "過去ログ閲覧中に total のみ増えても消えない")
    surface.updateScrollbar(ScrollbarState(total: 240, offset: 60, len: 40))
    XCTAssertNil(visibleHoverText(surface), "offset 変化で消える")

    try showHover("https://example.com/sb-len", on: surface, ptr: ptr)
    surface.updateScrollbar(ScrollbarState(total: 240, offset: 60, len: 45))
    XCTAssertNil(visibleHoverText(surface), "len 変化で消える")
  }

  func testHoverClearsOnUIStateTransitionsWindowDeactivationAndDetach() throws {
    let fx = try makeTerminalFixture(workspaceCount: 2)
    let (window, wc, surface, ptr) = (fx.window, fx.controller, fx.surface, fx.surfacePtr)
    window.pointer = surfacePoint(surface, x: 160, y: 160)

    surface.showSearch()
    flush(window)
    let searchBar = try XCTUnwrap(surface.searchBar)
    try showHover("https://example.com/zorder", on: surface, ptr: ptr)
    let hover = try XCTUnwrap(surface.linkHover)
    let hoverIndex = try XCTUnwrap(surface.subviews.firstIndex(of: hover))
    let searchIndex = try XCTUnwrap(surface.subviews.firstIndex(of: searchBar))
    XCTAssertLessThan(hoverIndex, searchIndex, "ホバーオーバーレイは検索バーより背面へ配置する")
    surface.showSearch()
    XCTAssertNil(visibleHoverText(surface), "showSearch 呼び出しで即消える")
    searchBar.onClose?()

    try showHover("https://example.com/palette", on: surface, ptr: ptr)
    wc.showWorkspacePalette()
    XCTAssertNil(visibleHoverText(surface), "前面パレット表示で即消える")
    wc.dismissPalette()

    try showHover("https://example.com/editor", on: surface, ptr: ptr)
    fx.controller.faces(of: fx.tab.group).view.reduceMotion = false
    fx.controller.faces(of: fx.tab.group).view.show(.editor, animated: true)
    XCTAssertTrue(fx.controller.faces(of: fx.tab.group).view.isFading, "前提: エディター切替フェード中である")
    XCTAssertNil(visibleHoverText(surface), "エディター切替はフェード完了を待たず即消える")
    fx.controller.faces(of: fx.tab.group).view.show(.tab, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()

    try showHover("https://example.com/peek", on: surface, ptr: ptr)
    fx.controller.faces(of: fx.tab.group).view.show(.peek, animated: false)
    XCTAssertNil(visibleHoverText(surface), "⌥ 透かし切替で即消える")
    fx.controller.faces(of: fx.tab.group).view.show(.tab, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()

    for item in lifecycleClearCases(window: window, surface: surface) {
      item.prepare()
      try showHover("https://example.com/\(item.label)", on: surface, ptr: ptr)
      item.trigger()
      XCTAssertNil(visibleHoverText(surface), "\(item.label) で即消える")
      item.restore()
    }

    try showHover("https://example.com/detach", on: surface, ptr: ptr)
    wc.session.switchWorkspace(to: 1)
    XCTAssertNil(surface.window, "前提: ワークスペース切替で旧端末はウィンドウから外れる")
    XCTAssertNil(surface.linkHover, "デタッチ時にオーバーレイを破棄する")

    wc.session.switchWorkspace(to: 0)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertNotNil(surface.window)
    try showHover("https://example.com/reattached", on: surface, ptr: ptr)
    XCTAssertEqual(visibleHoverText(surface), "https://example.com/reattached")
  }

  func testRealTerminalCommandHoverShowsPreviewAndPreservesCommandClick() throws {
    let fx = try makeLiveLinksFixture()
    let (window, surface) = (fx.window, fx.surface)
    let cmdDown = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [.command], in: window)
    let cmdUp = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [], in: window)

    let pOsc8 = cellCenter(in: surface, col: 2, row: 0)
    window.pointer = pOsc8
    NSCursor.arrow.set()
    surface.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: pOsc8, flags: [], in: window))
    surface.flagsChanged(with: cmdDown)
    pumpMain(
      until: {
        self.visibleHoverText(surface) == "orbe-test://hover-e2e"
          && surface.mouseShape == GHOSTTY_MOUSE_SHAPE_POINTER
      },
      timeout: 5, "実 libghostty から OSC 8 リンクのホバー URL と指カーソルが反映される")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    let pRegex = cellCenter(in: surface, col: 4, row: 1)
    window.pointer = pRegex
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: pRegex, flags: [.command], in: window))
    pumpMain(
      until: { self.visibleHoverText(surface) == "https://example.com/orbe-regex" },
      timeout: 5, "実 libghostty から正規表現リンクのホバー URL が表示される")
    XCTAssertEqual(
      surface.linkHover?.model.display?.runs.filter { $0.tone == .primary }.map(\.text),
      ["example.com"])

    window.pointer = pOsc8
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: pOsc8, flags: [.command], in: window))
    pumpMain(
      until: { self.visibleHoverText(surface) == "orbe-test://hover-e2e" },
      timeout: 5, "OSC 8 リンクのホバーへ戻る")
    surface.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: pOsc8, flags: [.command], in: window))
    surface.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: pOsc8, flags: [.command], in: window))
    pumpMain(until: { window.attachedSheet != nil }, timeout: 5, "ホバー表示中でも ⌘+クリックが透過してシートが開く")
    let sheet = try XCTUnwrap(window.attachedSheet)
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertNil(window.attachedSheet)

    surface.flagsChanged(with: cmdUp)
    XCTAssertNil(visibleHoverText(surface))
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_TEXT)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam)
  }

  func testTopLeftRetreatReservesSearchBarWidthUntilSearchCloses() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    window.setContentSize(NSSize(width: 480, height: 500))
    window.contentView?.layoutSubtreeIfNeeded()
    let surfaceWidth = surface.bounds.width
    window.pointer = surfacePoint(surface, x: surfaceWidth / 2, y: 20)

    surface.showSearch()
    flush(window)
    let searchBar = try XCTUnwrap(surface.searchBar)
    let longURL =
      "https://github.com/nakashima-takeo/orbe/blob/main/"
      + "Sources/Orbe/Core/Terminal/SurfaceView+LinkHover.swift"
    XCTAssertTrue(dispatchMouseOverLink(longURL, surface: ptr))
    nextTurn()

    let overlay = try XCTUnwrap(surface.linkHover)
    XCTAssertFalse(overlay.isHidden)
    XCTAssertEqual(overlay.model.corner, .topLeft)
    let expectedWithSearch =
      max(
        0, surfaceWidth - LinkHoverPlacement.inset - SurfaceView.linkHoverSearchBarReservedTrailing)
    XCTAssertEqual(overlay.model.maxWidth, expectedWithSearch, "検索バー表示中は右側占有幅を控除する")

    searchBar.onClose?()
    XCTAssertEqual(
      overlay.model.maxWidth, max(0, surfaceWidth - LinkHoverPlacement.inset * 2),
      "検索バーを閉じると .topLeft 許容幅の控除が解除される")
  }
}
