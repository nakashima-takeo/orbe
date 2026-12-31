import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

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

  func testWindowControllerTransitionsClearHoverRestoreArrowCursorAndRespectZOrder() throws {
    let fx = try makeWindowControllerHarnessFixture()
    let (window, wc, faces, host, textView) = (
      fx.window, fx.controller, fx.faces, fx.host, fx.textView
    )
    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect

    try sendHover(at: linkRect, in: textView, window: window)
    let overlay = try XCTUnwrap(host.linkHover)
    XCTAssertTrue(host.subviews.last === overlay, "LinkHoverOverlay はホスト内最前面にある")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    wc.showWorkspacePalette()
    XCTAssertNil(visibleHoverText(host), "前面パレットで即消去")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "前面パレット表示時に残留指カーソルを矢印へ戻す")
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNil(visibleHoverText(host), "前面パレット表示中は再出現を拒否")
    XCTAssertFalse(NSCursor.current === NSCursor.pointingHand)
    wc.dismissPalette()

    let transitions: [TransitionCase] = [
      .init("タブ改名開始", expectedCursor: .iBeam, { wc.beginTabRename() }, { wc.endTabRename() }),
      .init(
        "エディター切替", { faces.show(.editor, animated: false) }, { faces.show(.tab, animated: false) }),
      .init("⌥ 透かし", { faces.show(.peek, animated: false) }, { faces.show(.tab, animated: false) }),
      .init("別タブ切替", { wc.session.select(0) }, { wc.session.select(1) }),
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

    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    try XCTUnwrap(wc.activeTab?.harnessBody).detachForClose()
    host.removeFromSuperview()
    XCTAssertNil(host.linkHover, "デタッチで LinkHoverOverlay を破棄")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "窓離脱で残留指カーソルを矢印へ戻す")
  }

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

    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    host.clearHoveredLink()
    XCTAssertNil(visibleHoverText(host))
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "所有中・遮蔽なしの通常クリアは I ビームへ戻る")

    host.addSubview(cover)
    NSCursor.crosshair.set()
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNil(visibleHoverText(host), "前面ビュー遮蔽中はホバーしない")
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビュー上のカーソルを奪わない")
    cover.removeFromSuperview()

    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    host.addSubview(cover)
    NSCursor.crosshair.set()
    host.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.crosshair, "前面ビューが設定済みの別カーソルを潰さない")
    cover.removeFromSuperview()

    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    host.addSubview(cover)
    host.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "前面遮蔽時に残留した指カーソルを矢印へ戻す")
    cover.removeFromSuperview()

    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    window.pointer = NSPoint(x: -50, y: -50)
    host.clearHoveredLink()
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "窓外ポインタ時はカーソルを上書きしない")
  }

  func testWindowControllerComposerFocusPreservedOnLinkClickAndUpdateToastRetreat() throws {
    let fx = try makeWindowControllerHarnessFixture()
    let (window, wc, host, stream, textView) = (
      fx.window, fx.controller, fx.host, fx.stream, fx.textView
    )
    placeOffscreen(window)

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
