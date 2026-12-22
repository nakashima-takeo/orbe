import AppKit
import Carbon.HIToolbox
import GhosttyKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `Actions.handleAction(GHOSTTY_ACTION_MOUSE_OVER_LINK)` の同期バイト複製・世代ガード、
/// `SurfaceView+LinkHover` のライブ不変条件と全張り付き防止トリガー（非フォーカス時含む `⌘` 解放・
/// スクロール・スクロールバー変化・前面 UI・ウィンドウ非アクティブ化・デタッチ）、および実 libghostty + PTY
/// での `⌘` ホバー表示と既存 `⌘+クリック` の透過を守る。
///
/// 壊れると何が起きるか。解放済み C バッファ参照や不正 UTF-8 で表示が崩れる・クラッシュする、クリア後の
/// 遅延通知で古い URL が復活する、非アクティブ窓や前面ビュー越しに誤表示される、リンク外移動・`⌘` 解除・
/// スクロール・画面切替後にチップが張り付く、過去ログ閲覧中の末尾出力だけでホバーが消える、ホバー表示が
/// 既存の `⌘+クリック` を壊す。
@MainActor
final class SurfaceLinkHoverTests: OrbeTestCase {
  /// `MOUSE_OVER_LINK` は同期バイト複製（埋込 NUL 保持・不正 UTF-8 損失許容）・空通知クリア・世代ガード・
  /// ライブ不変条件（キー窓・可視・ポインタ所有）を守り、表示中も `ownsPointer` を壊さない。
  func testMouseOverLinkDecodesSafelyAndGuardsGenerationAndLivePreconditions() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let center = surfacePoint(surface, x: 200, y: 200)
    window.pointer = center

    // 1. 同期複製・埋込 NUL・不正 UTF-8: コールバック直後に C バッファを破壊しても安全に復元される。
    var bytes = Array("https://evil.example/a\0b".utf8) + [0xFF, 0xFE]
    XCTAssertTrue(dispatchMouseOverLink(bytes: &bytes, mutateAfter: 0x41, surface: ptr))
    nextTurn()
    XCTAssertEqual(
      visibleHoverText(surface), "https://evil.example/a\\u{0000}b\u{FFFD}\u{FFFD}",
      "同期コピー後に元バッファが上書きされても埋込 NUL と不正 UTF-8 の代替文字を保持して表示する")
    XCTAssertTrue(
      window.contentView?.hitTest(center) === surface,
      "ホバー表示中でも端末の ownsPointer / hitTest 契約を維持する")

    // 2. 空通知（len == 0 / url == nil）で即非表示になる。
    XCTAssertTrue(dispatchEmptyMouseOverLink(surface: ptr))
    nextTurn()
    XCTAssertNil(visibleHoverText(surface))

    // 3. 世代ガード: 対の陽性確認と同一時点（nextTurn()）でクリア前の古い通知が破棄される。
    XCTAssertTrue(dispatchMouseOverLink("https://example.com/live", surface: ptr))
    nextTurn()
    XCTAssertEqual(
      visibleHoverText(surface), "https://example.com/live",
      "対の陽性: clearHoveredLink を挟まなければ nextTurn() 時点で反映される")

    XCTAssertTrue(dispatchMouseOverLink("https://example.com/stale", surface: ptr))
    surface.clearHoveredLink()
    nextTurn()
    XCTAssertNil(visibleHoverText(surface), "クリア前に積まれた古い通知は世代不一致で復活しない")

    // 4. ライブ不変条件: 非キー窓・非表示・前面ビュー遮蔽では表示しない。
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

    let cover = NSView(frame: fx.tab.group.view.bounds)
    fx.tab.group.view.addSubview(cover)
    XCTAssertTrue(dispatchMouseOverLink("https://example.com/covered", surface: ptr))
    nextTurn()
    XCTAssertNil(visibleHoverText(surface), "前面ビューに遮蔽されているときは表示しない")
    cover.removeFromSuperview()

    XCTAssertTrue(dispatchMouseOverLink("https://example.com/restored", surface: ptr))
    nextTurn()
    XCTAssertEqual(visibleHoverText(surface), "https://example.com/restored")
  }

  /// ポインタ退避・前面進入・`mouseExited`・`⌘` 解放（非 `firstResponder` 時の `OrbeWindow` 経路含む）・
  /// スクロール・スクロールバー変化（`total` のみ増加は維持）の各挙動を守る。
  func testHoverClearsOnPointerExitCommandReleaseAndViewportScroll() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    let mid = surfacePoint(surface, x: 200, y: 200)
    let lowerLeft = surfacePoint(surface, x: 80, y: 20)
    window.pointer = mid

    // 1. 露出ポインタ移動による退避・前面ビュー進入・mouseExited。
    try showHover("https://github.com/nakashima-takeo/orbe/pull/608", on: surface, ptr: ptr)
    window.pointer = lowerLeft
    surface.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: lowerLeft, flags: [], in: window))
    XCTAssertEqual(surface.linkHover?.model.corner, .bottomRight, "左下帯進入で右下へ退避する")

    let cover = NSView(frame: NSRect(x: 400, y: 0, width: 400, height: 500))
    fx.tab.group.view.addSubview(cover)
    let coveredPoint = cover.convert(NSPoint(x: 100, y: 100), to: nil)
    surface.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: coveredPoint, flags: [], in: window))
    XCTAssertNil(visibleHoverText(surface), "前面ビュー上への mouseMoved で消える")
    cover.removeFromSuperview()

    window.pointer = mid
    try showHover("https://example.com/exit", on: surface, ptr: ptr)
    surface.mouseExited(with: try makeExitEvent(at: mid, in: window))
    XCTAssertNil(visibleHoverText(surface), "mouseExited で消える")

    // 2. ⌘ 解放: firstResponder 時および非 firstResponder（検索バー入力中）の OrbeWindow 経路。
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

    // 3. スクロール（ゼロ delta は維持・非ゼロ delta と scrollToRow で消去）と SCROLLBAR 変化。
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

  /// 検索バー表示と Z 順・前面パレット・エディター／`⌥` 透かし切替・`wantsRendering`／`viewDidHide`／
  /// `resignFirstResponder`・窓非アクティブ化・デタッチ／再アタッチの各ライフサイクルを守る。
  func testHoverClearsOnUIStateTransitionsWindowDeactivationAndDetach() throws {
    let fx = try makeTerminalFixture(workspaceCount: 2)
    let (window, wc, surface, ptr) = (fx.window, fx.controller, fx.surface, fx.surfacePtr)
    window.pointer = surfacePoint(surface, x: 160, y: 160)

    // 1. 検索バー既出状態での初回ホバー遅延生成でも、linkHover は searchBar より背面に置かれる。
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

    // 2. 前面パレット表示・エディター切替・⌥ 透かし（フェード完了を待たず即時消去）。
    try showHover("https://example.com/palette", on: surface, ptr: ptr)
    wc.showWorkspacePalette()
    XCTAssertNil(visibleHoverText(surface), "前面パレット表示で即消える")
    wc.dismissPalette()

    try showHover("https://example.com/editor", on: surface, ptr: ptr)
    fx.tab.group.view.reduceMotion = false
    fx.tab.group.view.show(.editor, animated: true)
    XCTAssertTrue(fx.tab.group.view.isFading, "前提: エディター切替フェード中である")
    XCTAssertNil(visibleHoverText(surface), "エディター切替はフェード完了を待たず即消える")
    fx.tab.group.view.show(.tab, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()

    try showHover("https://example.com/peek", on: surface, ptr: ptr)
    fx.tab.group.view.show(.peek, animated: false)
    XCTAssertNil(visibleHoverText(surface), "⌥ 透かし切替で即消える")
    fx.tab.group.view.show(.tab, animated: false)
    window.contentView?.layoutSubtreeIfNeeded()

    // 3. wantsRendering=false・viewDidHide・resignFirstResponder・窓／アプリ非アクティブ化。
    for item in lifecycleClearCases(window: window, surface: surface) {
      item.prepare()
      try showHover("https://example.com/\(item.label)", on: surface, ptr: ptr)
      item.trigger()
      XCTAssertNil(visibleHoverText(surface), "\(item.label) で即消える")
      item.restore()
    }

    // 4. ワークスペース切替によるデタッチでオーバーレイを破棄し、再アタッチ後に遅延再生成できる。
    try showHover("https://example.com/detach", on: surface, ptr: ptr)
    wc.switchWorkspace(to: 1)
    XCTAssertNil(surface.window, "前提: ワークスペース切替で旧端末はウィンドウから外れる")
    XCTAssertNil(surface.linkHover, "デタッチ時にオーバーレイを破棄する")

    wc.switchWorkspace(to: 0)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertNotNil(surface.window)
    try showHover("https://example.com/reattached", on: surface, ptr: ptr)
    XCTAssertEqual(visibleHoverText(surface), "https://example.com/reattached")
  }

  /// 実 libghostty + PTY で OSC 8 リンクと正規表現リンク双方に `⌘` ホバープレビューが表示され、
  /// 表示中のまま従来の `⌘+左クリック` が透過して確認シートを開く。
  func testRealTerminalCommandHoverShowsPreviewAndPreservesCommandClick() throws {
    let fx = try makeLiveLinksFixture()
    let (window, surface) = (fx.window, fx.surface)
    let cmdDown = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [.command], in: window)
    let cmdUp = try makeFlagsChanged(keyCode: UInt16(kVK_Command), flags: [], in: window)

    // 1. OSC 8 リンクへの ⌘ ホバーで実遷移先 URL と指カーソルが表示される。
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

    // 2. 正規表現 HTTPS リンクへ移動すると 2 トーン表示へ切り替わる。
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

    // 3. ホバー表示中のまま OSC 8 リンクを ⌘+左クリックしても透過して従来どおり確認シートが開く。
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

    // 4. ⌘ 解放でホバーが消え、通常テキストの I ビームへ戻る。
    surface.flagsChanged(with: cmdUp)
    XCTAssertNil(visibleHoverText(surface))
    XCTAssertEqual(surface.mouseShape, GHOSTTY_MOUSE_SHAPE_TEXT)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam)
  }

  /// 検索バー（`⌘F`）表示中に `.topLeft` へ退避したホバーチップは `SearchBar` の占有幅を控除し、
  /// 検索バーを閉じると控除が解除されて全幅へ広がる。
  func testTopLeftRetreatReservesSearchBarWidthUntilSearchCloses() throws {
    let fx = try makeTerminalFixture()
    let (window, surface, ptr) = (fx.window, fx.surface, fx.surfacePtr)
    // 狭幅下段帯中央へポインタを置き、左右とも minReadableWidth 未満で .topLeft 退避を発火させる。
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
