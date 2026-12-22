import AppKit
import Carbon.HIToolbox
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// テキストエンジン単一ホバー解決点（コード本文の `⌘` ホバー元記述文字列・通常文書スクロール追従・
/// 単独 `⌘` 押下維持と修飾クリック／ドラッグ／右クリック／焦点喪失／並列 diff 切替／絵の文主化解除・
/// `ZoneButton.linkPreview` の PR コメント／PR 概要通常ホバーと描き直し／スクロール追従・合成イベント非ちらつき）を守る。
///
/// 壊れると何が起きるか。コード本文でパーセント符号化前や Bidi 制御文字入り URL の実体が確認できない、
/// スクロールや選択クリック・並列 diff 切替後にホバーが張り付く、PR コメント／概要リンクが反応しない、
/// AppKit 合成イベントでホバーと指カーソルが明滅する。
@MainActor
final class SurfaceLinkHoverEngineTests: EngineTestCase {
  /// コード本文は焦点あり＋`⌘` ホバーでのみパーセント符号化前の元記述文字列を通知し、
  /// `⌘` 押下中のスクロールで別 URL 行へ追従更新・URL 外行で即消去し、`flagsChanged` の押下／解放にも追従する。
  func testCodeBodyCommandHoverReportsRawURLAndTracksScroll() throws {
    let rawURLA = "https://example.com/日本語/\u{202E}spoof"
    let rawURLB = "https://example.com/line-two"
    let bodyLines = (2..<40).map { "line \($0)" }.joined(separator: "\n")
    let text = "prefix \(rawURLA) suffix\nprefix \(rawURLB) suffix\n\(bodyLines)"
    let host = RecordingHost()
    let fx = makeCodeDocument(text: text, host: host)
    let (surface, stack, window) = (fx.surface, fx.stack, fx.window)
    let view = stack.place.view
    let urlPoint = try XCTUnwrap(findURLPoint(in: surface, rawURL: rawURLA))
    let windowPoint = view.convert(urlPoint, to: nil)
    window.pointer = windowPoint
    var liveFlags: NSEvent.ModifierFlags = []
    view.currentModifierFlags = { liveFlags }

    // 1. 無修飾では発火せず、⌘ 押下＋焦点ありで元記述文字列が通知される。
    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "無修飾のコード本文ホバーでは通知しない")

    liveFlags = [.command]
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertEqual(
      host.latestHoveredLink, rawURLA,
      "⌘ ホバーでパーセント符号化前の日本語・Bidi 制御文字を含む元記述文字列を返す")

    // 2. ⌘ 押下を維持したままスクロールすると、対の陽性として次行 URL へ切り替わり、URL 外行で消去される。
    surface.scroll(to: RowPosition(line: 1))
    stack.flush()
    XCTAssertEqual(
      host.latestHoveredLink, rawURLB,
      "対の陽性: ⌘ 押下中のスクロールでポインタ下の別 URL へ追従更新される")

    surface.scroll(to: RowPosition(line: 20))
    stack.flush()
    XCTAssertNil(host.latestHoveredLink, "⌘ 押下中でもスクロールで URL から外れると即消去する")

    // 3. 先頭へ戻し、flagsChanged での静止 ⌘ 押下／解放に追従する。
    liveFlags = []
    surface.scroll(to: RowPosition(line: 0))
    stack.flush()
    XCTAssertNil(host.latestHoveredLink)
    view.flagsChanged(
      with: try makeFlagsEvent(keyCode: UInt16(kVK_Command), flags: [.command], in: window))
    XCTAssertEqual(host.latestHoveredLink, rawURLA)
    view.flagsChanged(
      with: try makeFlagsEvent(keyCode: UInt16(kVK_Command), flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "⌘ 解放で即消去する")
  }

  /// コード本文の単独 `⌘` シングルクリック押下はホバーを維持し、`⌘⇧`・`⌘⌥`・`⌘` ダブルクリック・`⌃⌘`・
  /// 非リンク押下・ドラッグ開始・右クリック・窓非アクティブ化（`didResignKey`）では即座に消去する。
  func testCodeBodyCommandHoverClearsOnNonLinkPressModifiedClickDragAndContextMenu() throws {
    let rawURL = "https://example.com/click-check"
    let host = RecordingHost()
    let fx = makeCodeDocument(text: "prefix \(rawURL) suffix\n", host: host)
    let (surface, stack, window) = (fx.surface, fx.stack, fx.window)
    let view = stack.place.view
    let urlPoint = try XCTUnwrap(findURLPoint(in: surface, rawURL: rawURL))
    let urlWin = view.convert(urlPoint, to: nil)
    let nonLinkWin = view.convert(
      CGPoint(x: surface.surfaceLayout.column + 2, y: urlPoint.y), to: nil)
    window.pointer = urlWin

    func armHover() throws {
      view.mouseMoved(
        with: try makeMouseEvent(.mouseMoved, at: urlWin, flags: [.command], in: window))
      XCTAssertEqual(host.latestHoveredLink, rawURL, "前提: ⌘ ホバーが成立している")
    }

    // 1. 対の陽性: 単独 ⌘ シングルクリック押下中はホバーを維持し、離して開く瞬間にホバーを消去する。
    try armHover()
    view.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: urlWin, flags: [.command], in: window))
    XCTAssertEqual(host.latestHoveredLink, rawURL, "単独 ⌘ シングルクリック押下中はホバーを維持する")
    view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: urlWin, flags: [.command], in: window))
    XCTAssertNil(host.latestHoveredLink, "⌘ クリック発火時にホバーを即消去する")
    XCTAssertEqual(host.links, [rawURL])

    // 2. 選択操作となる修飾クリック・ダブルクリック・⌃ クリック・非リンク押下では即消去する。
    let clearPresses: [PressCase] = [
      PressCase(label: "⌘⇧ 選択延長クリック", point: urlWin, flags: [.command, .shift], clicks: 1),
      PressCase(label: "⌘⌥ マルチカーソルクリック", point: urlWin, flags: [.command, .option], clicks: 1),
      PressCase(label: "⌘ ダブルクリック", point: urlWin, flags: [.command], clicks: 2),
      PressCase(label: "⌃⌘ クリック", point: urlWin, flags: [.command, .control], clicks: 1),
      PressCase(label: "非リンク位置の押下", point: nonLinkWin, flags: [.command], clicks: 1),
    ]
    for item in clearPresses {
      try armHover()
      view.mouseDown(
        with: try makeMouseEvent(
          .leftMouseDown, at: item.point, flags: item.flags, clickCount: item.clicks, in: window))
      XCTAssertNil(host.latestHoveredLink, "\(item.label) で即消去する")
      view.mouseUp(
        with: try makeMouseEvent(
          .leftMouseUp, at: item.point, flags: item.flags, clickCount: item.clicks, in: window))
    }

    // 3. ドラッグ開始・右クリック・窓 didResignKey で即消去する。
    try armHover()
    view.mouseDragged(
      with: try makeMouseEvent(.leftMouseDragged, at: urlWin, flags: [.command], in: window))
    XCTAssertNil(host.latestHoveredLink, "ドラッグ開始で即消去する")

    try armHover()
    _ = view.menu(for: try makeMouseEvent(.rightMouseDown, at: urlWin, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "右クリックメニュー要求で即消去する")

    try armHover()
    window.answersAsKey = false
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    XCTAssertNil(host.latestHoveredLink, "窓 didResignKey で即消去する")
  }

  /// コード本文の `⌘` ホバーは、並列 diff の左右切替（`makeKey`）・絵区画の選べる文への主移動
  /// （`stackTextDidTakePrimary`）・フォーカス喪失（`makeFirstResponder(nil)`）のいずれでも即座に消去する。
  func testCodeBodyCommandHoverClearsOnFocusLossPairSwitchAndStackTextPrimary() throws {
    let rawURL = "https://example.com/pair-left"
    let fx = makePairAndSelectablePictureFixture(leftText: "see \(rawURL) end\n")
    let (host, stack, left, right, window) = (fx.host, fx.stack, fx.left, fx.right, fx.window)
    let view = stack.place.view
    let localURL = try XCTUnwrap(findURLPoint(in: left, rawURL: rawURL))
    let origin = stack.place.origin(of: left)
    let urlWin = view.convert(CGPoint(x: localURL.x + origin.x, y: localURL.y + origin.y), to: nil)
    window.pointer = urlWin

    func armLeftHover() throws {
      window.makeFirstResponder(view)
      stack.makeKey(left)
      stack.place.returnPrimaryToKeySurface()
      view.mouseMoved(
        with: try makeMouseEvent(.mouseMoved, at: urlWin, flags: [.command], in: window))
      XCTAssertEqual(host.latestHoveredLink, rawURL, "前提: 左面の ⌘ ホバーが成立している")
    }

    try armLeftHover()
    stack.makeKey(right)
    XCTAssertNil(host.latestHoveredLink, "並列 diff の左右切替でコード本文の ⌘ ホバーを即消去する")

    try armLeftHover()
    stack.place.stackTextDidTakePrimary()
    XCTAssertNil(host.latestHoveredLink, "絵区画の選べる文が主になるとコード本文の ⌘ ホバーを即消去する")

    try armLeftHover()
    window.makeFirstResponder(nil)
    XCTAssertNil(host.latestHoveredLink, "フォーカス喪失でコード本文の ⌘ ホバーを即消去する")
  }

  /// 絵の差し込み（PR コメント）とスタック絵区画（PR 概要）の `ZoneButton.linkPreview` は
  /// 通常ホバーで通知され、非リンク UI ボタンを除外し、`linkPreview` 変更の `redrawZone` とスクロールに追従し、
  /// 通常押下維持・`⌃`/非リンク押下・ドラッグ・右クリック・退出・非表示・デタッチで正しく解除する。
  func testZoneButtonNormalHoverTracksRedrawScrollAndClearsOnInteraction() throws {
    let fx = makePullRequestZonesFixture()
    let (host, stack, window, view) = (fx.host, fx.stack, fx.window, fx.stack.place.view)

    // 1. PR 概要の Markdown リンク（通常ホバー、⌘ 不要）と同一矩形の linkPreview 更新 redrawZone。
    let overviewLinkWin = view.convert(CGPoint(x: 40, y: 20), to: nil)
    window.pointer = overviewLinkWin
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: overviewLinkWin, flags: [], in: window))
    XCTAssertEqual(host.latestHoveredLink, fx.overviewURL, "PR 概要のリンクボタンは通常ホバーで通知される")

    fx.setOverviewURL("https://github.com/nakashima-takeo/orbe/pull/700")
    stack.redrawZone(fx.overviewZone)
    stack.flush()
    XCTAssertEqual(
      host.latestHoveredLink, fx.overviewURL,
      "同一矩形のまま linkPreview のみ変わった描き直しでもホバー URL が更新される")

    // PR 概要のリンク押下中はホバーを維持し、⌃ クリック押下では即消去する（isStackLinkPress）。
    view.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: overviewLinkWin, flags: [], in: window))
    XCTAssertEqual(host.latestHoveredLink, fx.overviewURL, "PR 概要のリンク押下中はホバーを維持する")
    view.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: overviewLinkWin, flags: [], in: window))
    view.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: overviewLinkWin, flags: [.control], in: window))
    XCTAssertNil(host.latestHoveredLink, "PR 概要の ⌃ クリック押下では即消去する")
    view.mouseUp(
      with: try makeMouseEvent(.leftMouseUp, at: overviewLinkWin, flags: [.control], in: window))

    // 2. linkPreview == nil の UI ボタン上ではプレビューを出さない。
    let uiButtonWin = view.convert(CGPoint(x: 180, y: 20), to: nil)
    window.pointer = uiButtonWin
    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: uiButtonWin, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "非リンク UI ボタン上では URL プレビューを出さない")

    // 3. PR コメント zone 内のリンクボタンは通常ホバーで通知され、フォーカス喪失では消えずスクロール離脱で消える。
    let commentBlock = try XCTUnwrap(
      fx.surface.rows.block(ofZone: ObjectIdentifier(fx.commentZone)))
    let commentButtonY = 60 + CGFloat(fx.surface.rows.top(ofBlock: commentBlock)) + 18
    let commentLinkWin = view.convert(
      CGPoint(x: fx.surface.surfaceLayout.text.minX + 40, y: commentButtonY), to: nil)
    window.pointer = commentLinkWin
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: commentLinkWin, flags: [], in: window))
    XCTAssertEqual(host.latestHoveredLink, "https://example.com/pr-comment")

    stack.place.updateFocus(false)
    XCTAssertEqual(
      host.latestHoveredLink, "https://example.com/pr-comment",
      "フォーカス喪失で通常ホバーの PR リンクは消さない")

    stack.placePosition(SIMD2(0, 160))
    stack.flush()
    XCTAssertNil(host.latestHoveredLink, "スクロールでリンクボタンがポインタから外れると即消去する")

    // 4. 押下維持・⌃/非リンク押下・ドラッグ・右クリック・exit/hide/detach の解除。
    stack.placePosition(.zero)
    stack.flush()
    try assertZoneLinkInteractionsAndClears(
      at: commentLinkWin, offLink: uiButtonWin, view: view, host: host, window: window)
  }

  /// AppKit 合成の `.cursorUpdate`（座標 `(0, 0)`・修飾キー空）や修飾キー空の `.mouseEntered` が届いても、
  /// 現在のポインタ位置と修飾キー状態を参照して `⌘` ホバーの下線・指カーソル・プレビューがちらつかず維持・解除される。
  func testSyntheticCursorUpdateAndMouseEnteredPreserveCommandHoverState() throws {
    let rawURL = "https://example.com/cursor-update-stable"
    let host = RecordingHost()
    let fx = makeCodeDocument(text: "see \(rawURL) here\n", host: host)
    let (surface, stack, window) = (fx.surface, fx.stack, fx.window)
    let view = stack.place.view
    let urlPoint = try XCTUnwrap(findURLPoint(in: surface, rawURL: rawURL))
    let windowPoint = view.convert(urlPoint, to: nil)
    window.pointer = windowPoint
    var liveFlags: NSEvent.ModifierFlags = [.command]
    view.currentModifierFlags = { liveFlags }

    // 1. ⌘ ホバー成立中に AppKit 合成 .cursorUpdate（location: .zero, flags: []）が届いても維持される。
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertNotNil(surface.linkPointer)
    XCTAssertEqual(host.latestHoveredLink, rawURL)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    let syntheticCursorUpdate = try makeEnterExitEvent(.cursorUpdate, at: .zero, in: window)
    view.cursorUpdate(with: syntheticCursorUpdate)
    XCTAssertNotNil(surface.linkPointer, "合成 .cursorUpdate でも ⌘ 押下中は下線を維持する")
    XCTAssertEqual(host.latestHoveredLink, rawURL, "合成 .cursorUpdate でも ⌘ 押下中はプレビューを維持する")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "合成 .cursorUpdate でも指カーソルを維持する")

    // 2. ⌘ が離れている状態で合成 .cursorUpdate が届けば下線・指カーソル・プレビューともに消去される。
    liveFlags = []
    view.cursorUpdate(with: syntheticCursorUpdate)
    XCTAssertNil(surface.linkPointer, "⌘ 非押下時の合成 .cursorUpdate では下線を消去する")
    XCTAssertNil(host.latestHoveredLink, "⌘ 非押下時の合成 .cursorUpdate ではプレビューを消去する")
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "⌘ 非押下時の合成 .cursorUpdate では I ビームへ戻す")

    // 3. ⌘ 押下中に修飾キー空の .mouseEntered が届いても下線・指カーソル・プレビューが揃う。
    liveFlags = [.command]
    view.mouseEntered(with: try makeEnterExitEvent(.mouseEntered, at: windowPoint, in: window))
    XCTAssertNotNil(surface.linkPointer, "修飾キー空の .mouseEntered でも ⌘ 押下中は下線を付ける")
    XCTAssertEqual(host.latestHoveredLink, rawURL, "修飾キー空の .mouseEntered でも ⌘ 押下中はプレビューを出す")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "修飾キー空の .mouseEntered でも指カーソルになる")
  }
}
