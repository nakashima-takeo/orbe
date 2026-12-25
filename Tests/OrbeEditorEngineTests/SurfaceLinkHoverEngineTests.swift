import AppKit
import Carbon.HIToolbox
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceLinkHoverEngineTests: EngineTestCase {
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

    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "無修飾のコード本文ホバーでは通知しない")

    liveFlags = [.command]
    view.mouseMoved(
      with: try makeMouseEvent(.mouseMoved, at: windowPoint, flags: [.command], in: window))
    XCTAssertEqual(
      host.latestHoveredLink, rawURLA,
      "⌘ ホバーでパーセント符号化前の日本語・Bidi 制御文字を含む元記述文字列を返す")

    surface.scroll(to: RowPosition(line: 1))
    stack.flush()
    XCTAssertEqual(
      host.latestHoveredLink, rawURLB,
      "対の陽性: ⌘ 押下中のスクロールでポインタ下の別 URL へ追従更新される")

    surface.scroll(to: RowPosition(line: 20))
    stack.flush()
    XCTAssertNil(host.latestHoveredLink, "⌘ 押下中でもスクロールで URL から外れると即消去する")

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

    try armHover()
    view.mouseDown(
      with: try makeMouseEvent(.leftMouseDown, at: urlWin, flags: [.command], in: window))
    XCTAssertEqual(host.latestHoveredLink, rawURL, "単独 ⌘ シングルクリック押下中はホバーを維持する")
    view.mouseUp(with: try makeMouseEvent(.leftMouseUp, at: urlWin, flags: [.command], in: window))
    XCTAssertNil(host.latestHoveredLink, "⌘ クリック発火時にホバーを即消去する")
    XCTAssertEqual(host.links, [rawURL])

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

  func testZoneButtonNormalHoverTracksRedrawScrollAndClearsOnInteraction() throws {
    let fx = makePullRequestZonesFixture()
    let (host, stack, window, view) = (fx.host, fx.stack, fx.window, fx.stack.place.view)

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

    let uiButtonWin = view.convert(CGPoint(x: 180, y: 20), to: nil)
    window.pointer = uiButtonWin
    view.mouseMoved(with: try makeMouseEvent(.mouseMoved, at: uiButtonWin, flags: [], in: window))
    XCTAssertNil(host.latestHoveredLink, "非リンク UI ボタン上では URL プレビューを出さない")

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

    stack.placePosition(.zero)
    stack.flush()
    try assertZoneLinkInteractionsAndClears(
      at: commentLinkWin, offLink: uiButtonWin, view: view, host: host, window: window)
  }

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

    liveFlags = []
    view.cursorUpdate(with: syntheticCursorUpdate)
    XCTAssertNil(surface.linkPointer, "⌘ 非押下時の合成 .cursorUpdate では下線を消去する")
    XCTAssertNil(host.latestHoveredLink, "⌘ 非押下時の合成 .cursorUpdate ではプレビューを消去する")
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "⌘ 非押下時の合成 .cursorUpdate では I ビームへ戻す")

    liveFlags = [.command]
    view.mouseEntered(with: try makeEnterExitEvent(.mouseEntered, at: windowPoint, in: window))
    XCTAssertNotNil(surface.linkPointer, "修飾キー空の .mouseEntered でも ⌘ 押下中は下線を付ける")
    XCTAssertEqual(host.latestHoveredLink, rawURL, "修飾キー空の .mouseEntered でも ⌘ 押下中はプレビューを出す")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "修飾キー空の .mouseEntered でも指カーソルになる")
  }
}
