import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 実 `WindowController`・`GroupFacesView` 横断遷移（パレット・改名・エディター・`⌥` 透かし・
/// タブ切替・非表示・デタッチ）での即消去と窓内残留指カーソルの矢印復帰、前面ビュー非侵食・窓外非干渉、
/// オーバーレイ Z 順、コンポーザー焦点保持クリック、および実 `WindowController.updateState` のトースト退避を守る。
extension HarnessLinkHoverTests {
  private struct TransitionCase {
    let label: String
    let expectedCursor: NSCursor
    let enter: () -> Void
    let leave: () -> Void

    init(
      _ label: String,
      expectedCursor: NSCursor = .arrow,
      _ enter: @escaping () -> Void,
      _ leave: @escaping () -> Void
    ) {
      self.label = label
      self.expectedCursor = expectedCursor
      self.enter = enter
      self.leave = leave
    }
  }

  /// 実 `WindowController`・`GroupFacesView` の全横断遷移でプレビューが即消去され、
  /// 去る面・前面遮蔽・非表示・デタッチで窓内残留 `pointingHand` が `NSCursor.arrow` へ復帰し、
  /// オーバーレイが本文より手前の Z 順を保つ。
  func testWindowControllerTransitionsClearHoverRestoreArrowCursorAndRespectZOrder() throws {
    let fx = try makeWindowControllerHarnessFixture()
    let (window, wc, faces, host, textView) = (
      fx.window, fx.controller, fx.faces, fx.host, fx.textView
    )
    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect

    // 1. Z 順: LinkHoverOverlay はホスト内で本文ビューより手前にある。
    try sendHover(at: linkRect, in: textView, window: window)
    let overlay = try XCTUnwrap(host.linkHover)
    XCTAssertTrue(host.subviews.last === overlay, "LinkHoverOverlay はホスト内最前面にある")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    // 2. パレット表示中はクリア＋矢印復帰＆再出現拒否。
    wc.showWorkspacePalette()
    XCTAssertNil(visibleHoverText(host), "前面パレットで即消去")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "前面パレット表示時に残留指カーソルを矢印へ戻す")
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNil(visibleHoverText(host), "前面パレット表示中は再出現を拒否")
    XCTAssertFalse(NSCursor.current === NSCursor.pointingHand)
    wc.dismissPalette()

    // 3. 横断遷移（タブ改名は面可視のまま I ビーム復帰、去る面・非表示・遮蔽は矢印復帰）で即消去。
    let transitions: [TransitionCase] = [
      .init("タブ改名開始", expectedCursor: .iBeam, { wc.beginTabRename() }, { wc.endTabRename() }),
      .init(
        "エディター切替", { faces.show(.editor, animated: false) }, { faces.show(.tab, animated: false) }),
      .init("⌥ 透かし", { faces.show(.peek, animated: false) }, { faces.show(.tab, animated: false) }),
      .init("別タブ切替", { wc.select(0) }, { wc.select(1) }),
      .init("ホスト非表示", { host.isHidden = true }, { host.isHidden = false }),
    ]
    for transition in transitions {
      try sendHover(at: linkRect, in: textView, window: window)
      XCTAssertNotNil(visibleHoverText(host), "前提: \(transition.label) 前にホバー中")
      XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
      transition.enter()
      XCTAssertNil(visibleHoverText(host), "\(transition.label) で即消去")
      XCTAssertTrue(
        NSCursor.current === transition.expectedCursor,
        "\(transition.label) で期待するカーソルへ復帰する")
      transition.leave()
    }

    // 4. タブ閉鎖と同じ順（`detachForClose()` → 窓離脱）で矢印復帰＋LinkHoverOverlay 破棄。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    try XCTUnwrap(wc.activeTab?.harnessBody).detachForClose()
    host.removeFromSuperview()
    XCTAssertNil(host.linkHover, "デタッチで LinkHoverOverlay を破棄")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "窓離脱で残留指カーソルを矢印へ戻す")
  }

  /// タブ閉鎖経路（`detachForClose()` → 窓離脱）で、窓内に残留した指カーソルを矢印へ戻し、
  /// オーバーレイを破棄する。
  func testDetachForCloseThenWindowRemovalRestoresArrowCursor() throws {
    let fx = try makeWindowControllerHarnessFixture()
    let (window, host, textView) = (fx.window, fx.host, fx.textView)
    let tab = try XCTUnwrap(fx.controller.activeTab)
    let body = try XCTUnwrap(tab.harnessBody)
    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect

    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    body.detachForClose()
    host.removeFromSuperview()
    XCTAssertNil(host.linkHover, "閉鎖離脱で LinkHoverOverlay を破棄")
    XCTAssertTrue(
      NSCursor.current === NSCursor.arrow,
      "detachForClose 後の窓離脱でも iBeam へ潰れず矢印へ復帰する")
  }

  /// ポインタ所有中・遮蔽なしの通常クリアは `iBeam` へ戻り、前面ビュー遮蔽中は前面のカーソルを奪わず、
  /// 非所有で窓内に指カーソルが残留している場合に限り矢印へ戻し、別カーソルや窓外には干渉しない。
  func testCursorSafetyAgainstForegroundCoverAndOutsideWindow() throws {
    let fx = try makeHostedHarnessStreamFixture()
    let (window, host, stream, textView) = (fx.window, fx.host, fx.stream, fx.firstLinkView)
    defer {
      host.teardownLinkHover()
      window.contentView = nil
      stream.cancelBackgroundWork()
    }
    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect
    let cover = NSView(frame: host.bounds)

    // 0. ポインタ所有中・遮蔽なしの通常クリア（detaching: false）は I ビームへ戻る。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    host.clearHoveredLink()
    XCTAssertNil(visibleHoverText(host))
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "所有中・遮蔽なしの通常クリアは I ビームへ戻る")

    // 1. 前面ビュー遮蔽中はホバー成立せず、前面ビューのカーソルを奪わない。
    host.addSubview(cover)
    NSCursor.crosshair.set()
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNil(visibleHoverText(host), "前面ビュー遮蔽中はホバーしない")
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビュー上のカーソルを奪わない")
    cover.removeFromSuperview()

    // 2. 所有中にホバー成立後、前面が別カーソルを設定していればクリアで潰さない。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    host.addSubview(cover)
    NSCursor.crosshair.set()
    host.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビューが設定済みの別カーソルを潰さない")
    cover.removeFromSuperview()

    // 3. 所有中にホバー成立後、前面遮蔽で指カーソルが残留していれば矢印へ戻す。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    host.addSubview(cover)
    host.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "前面遮蔽時に残留した指カーソルを矢印へ戻す")
    cover.removeFromSuperview()

    // 4. ポインタが窓外へ出た後のクリアでは他アプリのカーソルへ干渉しない。
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    window.pointer = NSPoint(x: -50, y: -50)
    host.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "窓外ポインタ時はカーソルを上書きしない")
  }

  /// 実 `WindowController` 経路で、コンポーザー入力欄に焦点がある状態での 4pt 未満リンククリックが
  /// 焦点を奪わず URL を開くこと、および実 `WindowController.updateState` の更新トースト表示時に
  /// 下端帯ホバーが右下トーストを避けて左上へ退避することを守る。
  func testWindowControllerComposerFocusPreservedOnLinkClickAndUpdateToastRetreat() throws {
    let fx = try makeWindowControllerHarnessFixture()
    let (window, wc, host, stream, textView) = (
      fx.window, fx.controller, fx.host, fx.stream, fx.textView
    )
    placeOffscreen(window)

    // 1. コンポーザー入力欄に焦点がある状態で実 deliverClick（OrbeWindow.onWillLeftMouseDown 経路）で
    //    4pt 未満リンククリックしても焦点を奪わず URL を開く。
    var opened: [URL] = []
    host.linkHoverController.openURLHandler = { opened.append($0) }
    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    XCTAssertTrue(window.makeFirstResponder(composer), "前提: コンポーザー入力欄に焦点がある")
    let linkHit = try hitRect(for: "https://example.com/composite", in: textView)
    let centerInWindow = textView.convert(
      NSPoint(x: linkHit.rect.midX, y: linkHit.rect.midY), to: nil)
    deliverClick(at: centerInWindow, in: window)
    XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/composite"])
    XCTAssertTrue(
      window.firstResponder === composer,
      "実 WindowController 経路でも 4pt 未満クリックはコンポーザー入力欄の焦点を奪わない")

    // 2. 実 WindowController.updateState の更新トースト表示中かつストリーム下端 < 116pt で左上退避。
    wc.updateState.markReady(
      UpdateState.ReadyInfo(
        version: "0.28.0", notes: DesignSceneFixtures.updateSampleNotes, date: nil,
        size: 13_000_000))
    flush(window)
    let viewportInWindow = host.convert(host.linkHoverViewportRect, to: nil)
    XCTAssertLessThan(viewportInWindow.minY, UpdateToastView.linkHoverClearanceHeight)

    let bottomLeftWindowPoint = host.convert(
      NSPoint(x: host.linkHoverViewportRect.minX + 60, y: host.linkHoverViewportRect.minY + 12),
      to: nil)
    XCTAssertTrue(
      host.linkHoverController.updateHover(
        owner: textView, link: linkHit.payload, windowPoint: bottomLeftWindowPoint))
    let overlay = try XCTUnwrap(host.linkHover)
    XCTAssertEqual(
      overlay.model.corner, .topLeft,
      "下端帯重なり＋トースト表示中は右下トーストを避けて左上へ退避する")
  }
}
