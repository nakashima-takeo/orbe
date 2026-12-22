import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// `HarnessTabHostView`・`HarnessLinkHoverController`・`HarnessTabScreenView`・`HarnessStreamModel` の
/// 通常ホバー（修飾キー不要）・複合リンク内コードチップ強調・隣接同一 URL 分離・正規化 URL 表示・
/// 複数段落交差 `mouseExited` 保護・ホバー中限定の動的監視（縦横スクロール・`.stream` アンカー変化）・
/// 実 `/` 補完連動・モデル構造変化による全解除経路を守る。
extension HarnessLinkHoverTests {
  /// 実ハーネスストリーム上で修飾キーなしの通常ホバーが、複合リンク（テキスト＋コードチップ左パディング帯）・
  /// 隣接同一 URL リンクの左→右切替・IDN 正規化 URL・複数段落交差 `mouseExited` 保護・
  /// リンク外移動での `iBeam` 復帰とビューポート左下（コンポーザー上）配置を満たす。
  func testHarnessHostNormalHoverCompositeCodeChipNormalizedURLAndCrossParagraph() throws {
    let fx = try makeHostedHarnessStreamFixture()
    let (window, host, stream) = (fx.window, fx.host, fx.stream)
    defer {
      host.teardownLinkHover()
      window.contentView = nil
      stream.cancelBackgroundWork()
    }

    let firstView = fx.firstLinkView
    let secondView = fx.secondLinkView
    let compositeHits = allHitRects(for: "https://example.com/composite", in: firstView)
    XCTAssertGreaterThanOrEqual(compositeHits.count, 3, "前提: 複合リンクにテキストとコードチップ矩形がある")
    let sameHits = allHitRects(for: "https://example.com/same", in: firstView)
    XCTAssertEqual(sameHits.count, 2, "前提: 同一 URL 隣接リンクが 2 個体ある")
    XCTAssertNotEqual(sameHits[0].payload.id, sameHits[1].payload.id)

    // 1. 複合リンクのテキスト部・コードチップ左パディング帯双方で指カーソル＋同一 linkId 強調＋左下配置。
    NSCursor.arrow.set()
    try sendHover(at: compositeHits[0].rect, in: firstView, window: window)
    let overlay = try XCTUnwrap(host.linkHover)
    XCTAssertFalse(overlay.isHidden)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "リンク通常ホバーで指カーソルになる")
    XCTAssertEqual(visibleHoverText(host), "https://example.com/composite")
    XCTAssertEqual(firstView.harnessLayoutManager.hoveredLinkId, compositeHits[0].payload.id)
    XCTAssertEqual(overlay.frame, host.linkHoverViewportRect, "コンポーザー上の本文ビューポートへ配置")
    XCTAssertGreaterThan(overlay.frame.minY, 40, "コンポーザー領域より上に配置される")

    let chipHit = compositeHits[1]
    let chipLeftPad = NSPoint(x: chipHit.rect.minX + 1.5, y: chipHit.rect.midY)
    try sendHover(atLocalPoint: chipLeftPad, in: firstView, window: window)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)
    XCTAssertEqual(
      firstView.harnessLayoutManager.hoveredLinkId, compositeHits[0].payload.id,
      "リンク内コードチップのパディング帯でも同一 linkId 全体が強調される")

    // 2. 同一 URL 隣接リンクの左→右切替・IDN 正規化 URL・別段落交差 mouseExited 保護・リンク外 iBeam 復帰。
    try assertAdjacentNormalizedCrossParagraphAndExitToIBeam(
      window: window, host: host, firstView: firstView, secondView: secondView, sameHits: sameHits)
  }

  /// ホバー中限定の動的監視（縦スクロール・表横スクロール・`.stream` アンカー下端追従 vs 上端移動クリア）・
  /// `scrollWheel`・右クリック・実 `/` 補完表示・ログ開閉・セッション切替・`reloadAll`・画面モード切替・
  /// 非 key／非アクティブによる即消去を守る。
  func testStreamDynamicObserversSlashPopupAndModelClearTriggers() throws {
    let fx = try makeHostedHarnessStreamFixture()
    let (window, host, stream, textView) = (fx.window, fx.host, fx.stream, fx.firstLinkView)
    defer {
      host.teardownLinkHover()
      window.contentView = nil
      stream.cancelBackgroundWork()
    }
    let linkRect = try hitRect(for: "https://example.com/composite", in: textView).rect

    try assertScrollRightClickAndRealSlashPopupClear(
      window: window, host: host, stream: stream, textView: textView, linkRect: linkRect,
      tableLinkView: fx.tableLinkView)
    try assertModelTransitionsAnchorAndWindowStateClear(
      window: window, host: host, stream: stream, textView: textView, linkRect: linkRect)
  }
}

// MARK: - Stream Assertion Helpers

extension HarnessLinkHoverTests {
  private func assertAdjacentNormalizedCrossParagraphAndExitToIBeam(
    window: OrbeWindowFake,
    host: HarnessTabHostView,
    firstView: HarnessInlineLinkTextView,
    secondView: HarnessInlineLinkTextView,
    sameHits: [HarnessTextLayoutManager.LinkHitRect]
  ) throws {
    try sendHover(at: sameHits[0].rect, in: firstView, window: window)
    XCTAssertEqual(firstView.harnessLayoutManager.hoveredLinkId, sameHits[0].payload.id)
    try sendHover(at: sameHits[1].rect, in: firstView, window: window)
    XCTAssertEqual(firstView.harnessLayoutManager.hoveredLinkId, sameHits[1].payload.id)

    let normalized = "https://xn--r8jz45g.jp/%E3%83%86%E3%82%B9%E3%83%88"
    let idnHit = try hitRect(for: normalized, in: firstView)
    try sendHover(at: idnHit.rect, in: firstView, window: window)
    XCTAssertEqual(visibleHoverText(host), normalized, "IDN と非 ASCII パスは正規化 URL を表示する")

    let secondHit = try hitRect(for: "https://example.com/second", in: secondView)
    try sendHover(at: secondHit.rect, in: secondView, window: window)
    XCTAssertEqual(visibleHoverText(host), "https://example.com/second")
    XCTAssertNil(firstView.harnessLayoutManager.hoveredLinkId, "旧段落の強調は即座に消える")
    firstView.mouseExited(with: try makeEnterExitEvent(.mouseExited, in: window))
    XCTAssertEqual(visibleHoverText(host), "https://example.com/second", "旧段落の遅延 exit で誤消去しない")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    let nonLinkLocal = NSPoint(
      x: secondView.logicalBounds.minX + 2, y: secondView.logicalBounds.midY)
    XCTAssertNil(secondView.linkHit(at: nonLinkLocal), "前提: 非リンク文字座標")
    try sendHover(atLocalPoint: nonLinkLocal, in: secondView, window: window)
    XCTAssertNil(visibleHoverText(host), "リンク外移動で即消去される")
    XCTAssertNil(secondView.harnessLayoutManager.hoveredLinkId)
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "同一本文内のリンク外では I ビームへ戻る")
  }

  // swiftlint:disable:next function_parameter_count
  private func assertScrollRightClickAndRealSlashPopupClear(
    window: OrbeWindowFake,
    host: HarnessTabHostView,
    stream: HarnessStreamModel,
    textView: HarnessInlineLinkTextView,
    linkRect: NSRect,
    tableLinkView: HarnessInlineLinkTextView
  ) throws {
    let resetHover: () throws -> Void = {
      try self.sendHover(at: linkRect, in: textView, window: window)
      XCTAssertNotNil(self.visibleHoverText(host))
    }

    try resetHover()
    let streamClip = try XCTUnwrap(enclosingClipViews(of: textView).first)
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: streamClip)
    XCTAssertNil(visibleHoverText(host), "ストリーム縦スクロール bounds 変化で即消去")

    let tableHit = try hitRect(for: "https://example.com/table-link", in: tableLinkView)
    try sendHover(at: tableHit.rect, in: tableLinkView, window: window)
    XCTAssertEqual(visibleHoverText(host), "https://example.com/table-link")
    let tableClip = try XCTUnwrap(enclosingClipViews(of: tableLinkView).first)
    XCTAssertFalse(tableClip === streamClip, "前提: 表セルは内側の横スクロール NSClipView を持つ")
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: tableClip)
    XCTAssertNil(visibleHoverText(host), "表の横スクロール bounds 変化で即消去")

    try resetHover()
    let scrollCG = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -12, wheel2: 0,
        wheel3: 0))
    textView.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: scrollCG)))
    XCTAssertNil(visibleHoverText(host), "scrollWheel で即消去")

    try resetHover()
    let winPoint = textView.convert(NSPoint(x: linkRect.midX, y: linkRect.midY), to: nil)
    _ = textView.menu(for: try makeMouseEvent(.rightMouseDown, at: winPoint, in: window))
    XCTAssertNil(visibleHoverText(host), "右クリックメニュー要求で即消去")

    let composer = try XCTUnwrap(stream.focusCoordinator.composerTextView)
    XCTAssertTrue(window.makeFirstResponder(composer))
    stream.syncFirstResponder(composer)
    try resetHover()
    stream.composer.updateDraftFromUser("/mode")
    flush(window)
    XCTAssertTrue(host.linkHoverController.isSlashPopupVisible, "前提: 実 slashPopupLayer が可視を同期")
    XCTAssertNil(visibleHoverText(host), "実 / 補完表示で即消去")
    try sendHover(at: linkRect, in: textView, window: window)
    XCTAssertNil(visibleHoverText(host), "/ 補完表示中は再出現を拒否")
    stream.composer.updateDraftFromUser("")
    flush(window)
    XCTAssertFalse(host.linkHoverController.isSlashPopupVisible)
  }

  private func assertModelTransitionsAnchorAndWindowStateClear(
    window: OrbeWindowFake,
    host: HarnessTabHostView,
    stream: HarnessStreamModel,
    textView: HarnessInlineLinkTextView,
    linkRect: NSRect
  ) throws {
    let resetHover: () throws -> Void = {
      try self.sendHover(at: linkRect, in: textView, window: window)
      XCTAssertNotNil(self.visibleHoverText(host))
    }

    let workGroupId = try XCTUnwrap(
      stream.displayedItems.compactMap { item -> String? in
        if case .workGroup(let group) = item.kind { return group.id }
        return nil
      }.first)
    try resetHover()
    stream.toggleLogExpanded(workGroupId)
    XCTAssertNil(visibleHoverText(host), "個別作業まとめ行開閉で即消去")

    try resetHover()
    stream.toggleExpandAllLogs()
    XCTAssertNil(visibleHoverText(host), "⌃O 一括開閉で即消去")

    try resetHover()
    stream.inspectSession("s2")
    XCTAssertNil(visibleHoverText(host), "子セッション切替で即消去")
    stream.inspectSession(nil)
    flush(window)

    let refreshedView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first {
        !allHitRects(for: "https://example.com/composite", in: $0).isEmpty
      })
    let refreshedRect = try hitRect(for: "https://example.com/composite", in: refreshedView).rect
    try sendHover(at: refreshedRect, in: refreshedView, window: window)
    XCTAssertNotNil(visibleHoverText(host))
    installSampleMarkdownPreview(into: stream, extraNote: " 更新")
    XCTAssertNil(visibleHoverText(host), "reloadAll で即消去")
    flush(window)

    try assertStreamAnchorResizeFollowAndTopShiftClear(window: window, host: host, stream: stream)

    let liveView = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first {
        !allHitRects(for: "https://example.com/composite", in: $0).isEmpty
      })
    let liveRect = try hitRect(for: "https://example.com/composite", in: liveView).rect
    try sendHover(at: liveRect, in: liveView, window: window)
    window.isKey = false
    XCTAssertNil(visibleHoverText(host), "windowDidResignKey で即消去")
    window.isKey = true

    try sendHover(at: liveRect, in: liveView, window: window)
    NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
    XCTAssertNil(visibleHoverText(host), "appDidResignActive で即消去")

    try sendHover(at: liveRect, in: liveView, window: window)
    installSampleMarkdownPreview(into: stream, screenMode: .draft(banner: nil))
    XCTAssertNil(visibleHoverText(host), "ドラフト画面モード切替で即消去")
  }

  private func assertStreamAnchorResizeFollowAndTopShiftClear(
    window: OrbeWindowFake,
    host: HarnessTabHostView,
    stream: HarnessStreamModel
  ) throws {
    let view = try XCTUnwrap(
      findAll(HarnessInlineLinkTextView.self, in: host).first {
        !allHitRects(for: "https://example.com/composite", in: $0).isEmpty
      })
    let rect = try hitRect(for: "https://example.com/composite", in: view).rect
    try sendHover(at: rect, in: view, window: window)
    let anchor = try XCTUnwrap(stream.focusCoordinator.anchorView(for: .stream))
    let originalFrame = anchor.frame
    defer { anchor.frame = originalFrame }
    let initialTop = anchor.convert(anchor.bounds, to: nil).maxY

    let isSuperFlipped = anchor.superview?.isFlipped ?? false
    let shrunkBottom = NSRect(
      x: originalFrame.minX,
      y: isSuperFlipped ? originalFrame.minY : originalFrame.minY + 32,
      width: originalFrame.width,
      height: originalFrame.height - 32
    )
    anchor.frame = shrunkBottom
    XCTAssertEqual(anchor.convert(anchor.bounds, to: nil).maxY, initialTop, accuracy: 0.5)
    XCTAssertNotNil(visibleHoverText(host), "下端のみ変化時はリンク一致ならホバー継続")
    XCTAssertEqual(host.linkHover?.frame, host.linkHoverViewportRect, "オーバーレイ枠が新下端へ追従")

    let shiftedTop = NSRect(
      x: originalFrame.minX,
      y: isSuperFlipped ? originalFrame.minY + 28 : originalFrame.minY,
      width: originalFrame.width,
      height: originalFrame.height - 28
    )
    anchor.frame = shiftedTop
    XCTAssertLessThan(anchor.convert(anchor.bounds, to: nil).maxY, initialTop - 10)
    XCTAssertNil(visibleHoverText(host), "アンカー上端移動で即消去される")
  }
}
