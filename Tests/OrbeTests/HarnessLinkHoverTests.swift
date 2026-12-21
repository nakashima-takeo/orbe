import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス面の Markdown リンク通常ホバー（`linkGroupId` 統合・`TextRenderer` 矩形採取と座標一致・
/// ストリーム領域左下配置と退避・動的 `NSClipView` スクロール監視・`NSScroller` 非貫通・
/// ドラッグ／右クリック／オーバーレイ／画面切替／非アクティブ化／デタッチ再アタッチの張り付き防止）を守る。
@MainActor
final class HarnessLinkHoverTests: OrbeTestCase {
  /// 同一 URL の連続ラン（インラインコード内包を含む）は 1 つの `linkGroupId` にまとまり、
  /// 非リンクや別 URL を挟むと別 `linkGroupId` に分かれる。
  func testBuildSegmentsGroupsConsecutiveSameURLLinksIntoOneLinkGroup() throws {
    let urlA = try XCTUnwrap(URL(string: "https://example.com/a"))
    let urlB = try XCTUnwrap(URL(string: "https://example.com/b"))
    let runs: [HarnessMarkdownInlineRun] = [
      HarnessMarkdownInlineRun("see "),
      HarnessMarkdownInlineRun("foo ", link: urlA),
      HarnessMarkdownInlineRun("bar", style: [.code], link: urlA),
      HarnessMarkdownInlineRun(" baz", style: [.strong], link: urlA),
      HarnessMarkdownInlineRun(" and "),
      HarnessMarkdownInlineRun("other", link: urlB),
      HarnessMarkdownInlineRun(" again", link: urlA),
    ]
    let segments = HarnessInlineCodeSpacing.buildSegments(
      from: runs, baseFont: Theme.Typography.harnessMdBody)

    let plainBefore = segments.filter { $0.link == nil }
    XCTAssertTrue(plainBefore.allSatisfy { $0.linkGroupId == nil })

    let firstGroup = segments.filter {
      $0.text == "foo" || $0.text == " " || $0.text == "bar" || $0.text == " baz"
    }
    let firstGroupIds = Set(firstGroup.compactMap(\.linkGroupId))
    XCTAssertEqual(firstGroupIds.count, 1, "同一 URL の連続ランはインラインコード含め 1 グループに統合される")

    let urlBIds = Set(segments.filter { $0.link == urlB }.compactMap(\.linkGroupId))
    XCTAssertEqual(urlBIds.count, 1)
    XCTAssertNotEqual(firstGroupIds, urlBIds, "別 URL は別グループになる")

    let trailingUrlAIds = Set(
      segments.filter { $0.text == " again" }.compactMap(\.linkGroupId))
    XCTAssertEqual(trailingUrlAIds.count, 1)
    XCTAssertNotEqual(firstGroupIds, trailingUrlAIds, "非リンクや別 URL で途切れた同一 URL は新グループになる")
    XCTAssertEqual(
      segments.map(\.text).joined(), "see foo bar baz and other again",
      "コピー純度: 不可視文字が混入しない")
  }

  /// 実 `HarnessMarkdownInlineTextView` と `HarnessLinkHitAnchor` の座標が一致し、
  /// 通常ホバーで強調・左下プレビュー表示、非リンク移動・`NSScroller`・遮蔽・ジャンプバー・
  /// ドラッグ・右クリック・非アクティブ化・デタッチ再アタッチで張り付かず消える。
  func testRealMarkdownAnchorHoverShowsPreviewAndClearsOnAllGuards() throws {
    let fx = try makeRenderedMarkdownHost()
    let (window, host, controller) = (fx.window, fx.host, fx.controller)

    let linkPoint = fx.linkWindowPoint
    window.pointer = linkPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: linkPoint, in: window))
    XCTAssertTrue(controller.isHoveringLink, "通常ホバー（⌘ なし）でリンクホバーが成立する")
    XCTAssertEqual(controller.hoveredURL, fx.url.absoluteString)
    XCTAssertEqual(fx.anchor.itemState.hoveredLinkGroupId, fx.linkRect.linkGroupId)
    XCTAssertEqual(visibleHoverText(host), fx.url.absoluteString)
    XCTAssertEqual(host.linkHover?.model.corner, .bottomLeft)
    XCTAssertNil(host.linkHover?.hitTest(NSPoint(x: 20, y: 20)), "オーバーレイは hitTest を透過する")

    // 同一ブロック内の非リンク文字へ移すと即座に解除される。
    window.pointer = fx.plainWindowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: fx.plainWindowPoint, in: window))
    XCTAssertFalse(controller.isHoveringLink)
    XCTAssertNil(fx.anchor.itemState.hoveredLinkGroupId)
    XCTAssertNil(visibleHoverText(host))

    // 再ホバー後、NSScroller がポインタ下にあるときは貫通させない。
    window.pointer = linkPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: linkPoint, in: window))
    XCTAssertTrue(controller.isHoveringLink)
    let scroller = NSScroller(frame: host.bounds)
    host.addSubview(scroller)
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: linkPoint, in: window))
    XCTAssertFalse(controller.isHoveringLink, "NSScroller 上ではリンクホバーを貫通させない")
    scroller.removeFromSuperview()

    // 発言ジャンプバーのホバー・前面オーバーレイ・ドラッグ・右クリック・窓非アクティブ化で即消去される。
    try assertClearTrigger(
      "turnSpine", at: linkPoint, fx: fx,
      trigger: { controller.setTurnSpineHovered(true) },
      restore: { controller.setTurnSpineHovered(false) })
    try assertClearTrigger(
      "hostOverlay", at: linkPoint, fx: fx,
      trigger: {
        host.isHostOverlayPresented = { true }
        window.sendEvent(try self.makeMouseEvent(.mouseMoved, at: linkPoint, in: window))
      },
      restore: { host.isHostOverlayPresented = { false } })
    try assertClearTrigger(
      "leftMouseDragged", at: linkPoint, fx: fx,
      trigger: {
        window.sendEvent(try self.makeMouseEvent(.leftMouseDragged, at: linkPoint, in: window))
      })
    try assertClearTrigger(
      "rightMouseDown", at: linkPoint, fx: fx,
      trigger: {
        window.sendEvent(try self.makeMouseEvent(.rightMouseDown, at: linkPoint, in: window))
      })
    try assertClearTrigger(
      "resignKey", at: linkPoint, fx: fx,
      trigger: { window.isKey = false },
      restore: { window.isKey = true })
    try assertClearTrigger(
      "resignActive", at: linkPoint, fx: fx,
      trigger: {
        NotificationCenter.default.post(
          name: NSApplication.didResignActiveNotification, object: nil)
      })
    try assertClearTrigger(
      "viewDidHide", at: linkPoint, fx: fx,
      trigger: { host.isHidden = true },
      restore: { host.isHidden = false })
  }

  /// ホバー中のみ祖先 `NSClipView` を動的購読し、スクロール通知で即座にホバーと購読を解除する。
  /// また、デタッチ後の再アタッチでもアンカー登録を失わずにホバーを再開できる。
  func testDynamicClipViewObservationClearsOnScrollAndSurvivesDetachReattach() throws {
    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 800, height: 500))
    window.isKey = true
    holdUntilTestEnds(window)

    let faces = GroupFacesView(editor: EditorPaneView(root: TestScratch.caseDir.path))
    faces.frame = NSRect(x: 0, y: 0, width: 800, height: 500)
    window.contentView = faces

    let host = HarnessTabHostView()
    window.onDidSendPointerEvent = { [weak host] event in
      host?.handleDidSendPointerEvent(event)
    }
    faces.add(face: .harness(host))
    faces.show(face: .harness(host))
    flush(window)

    let scrollView = NSScrollView(frame: host.bounds)
    scrollView.autoresizingMask = [.width, .height]
    let docView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 1200))
    scrollView.documentView = docView
    host.setContent(scrollView)
    host.linkHoverController.updateStreamViewportRect(CGRect(x: 0, y: 0, width: 800, height: 340))

    let url = try XCTUnwrap(URL(string: "https://example.com/scroll-link"))
    let storage = HarnessLinkHitStorage()
    let itemState = HarnessLinkHoverItemState()
    let anchor = HarnessLinkHitAnchorView(
      storage: storage, itemState: itemState, controller: host.linkHoverController)
    anchor.frame = NSRect(x: 40, y: 200, width: 240, height: 24)
    docView.addSubview(anchor)
    storage.replace([
      HarnessLinkHitRect(linkGroupId: 0, url: url, rect: CGRect(x: 0, y: 0, width: 120, height: 22))
    ])
    host.linkHoverController.register(anchor)
    flush(window)

    XCTAssertEqual(host.linkHoverController.observedClipViewCount, 0, "非ホバー時は監視数ゼロ")
    let windowPoint = anchor.convert(NSPoint(x: 40, y: 10), to: nil)
    window.pointer = windowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: windowPoint, in: window))
    XCTAssertTrue(host.linkHoverController.isHoveringLink)
    XCTAssertEqual(host.linkHoverController.observedClipViewCount, 1, "ホバー中は祖先 NSClipView を動的購読する")

    // スクロール（boundsDidChange）で即座にホバーと購読が外れる。
    NotificationCenter.default.post(
      name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    XCTAssertFalse(host.linkHoverController.isHoveringLink, "祖先 NSClipView のスクロールで即解除する")
    XCTAssertEqual(host.linkHoverController.observedClipViewCount, 0, "解除後は購読も即解放する")

    // GroupFacesView 切替（エディター切替・全面全消去）でも即解除される。
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: windowPoint, in: window))
    XCTAssertTrue(host.linkHoverController.isHoveringLink)
    faces.show(.editor, animated: false)
    XCTAssertFalse(host.linkHoverController.isHoveringLink, "エディター切替で即解除する")
    faces.show(.tab, animated: false)
    flush(window)

    // デタッチ（ワークスペース切替相当）でオーバーレイを破棄しつつ、再アタッチ後にホバーを再開できる。
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: windowPoint, in: window))
    XCTAssertNotNil(host.linkHover)
    faces.removeFromSuperview()
    XCTAssertNil(host.linkHover, "デタッチ時にオーバーレイを破棄する")
    XCTAssertFalse(host.linkHoverController.isHoveringLink)

    window.contentView = faces
    flush(window)
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: windowPoint, in: window))
    XCTAssertEqual(visibleHoverText(host), url.absoluteString, "再アタッチ後もリンクホバーが機能する")
  }

  /// ホバー中に AppKit 合成の `.cursorUpdate`（座標 `(0, 0)`）が届いても、
  /// ウィンドウの現在ポインタ位置を参照してリンクホバーを維持する。
  func testSyntheticCursorUpdateUsesWindowPointerAndPreservesHover() throws {
    let fx = try makeRenderedMarkdownHost()
    let (window, host, controller) = (fx.window, fx.host, fx.controller)

    window.pointer = fx.linkWindowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: fx.linkWindowPoint, in: window))
    XCTAssertTrue(controller.isHoveringLink)
    XCTAssertEqual(visibleHoverText(host), fx.url.absoluteString)

    let syntheticCursorUpdate = try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: .cursorUpdate, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
    window.sendEvent(syntheticCursorUpdate)
    XCTAssertTrue(controller.isHoveringLink, "合成 .cursorUpdate でもウィンドウの現在ポインタでホバーを維持する")
    XCTAssertEqual(visibleHoverText(host), fx.url.absoluteString)

    // ポインタが非リンク文字へ移っていれば合成 .cursorUpdate でも解除される。
    window.pointer = fx.plainWindowPoint
    window.sendEvent(syntheticCursorUpdate)
    XCTAssertFalse(controller.isHoveringLink)
    XCTAssertNil(visibleHoverText(host))
  }

  // MARK: - Fixture

  private struct RenderedFixture {
    let window: OrbeWindowFake
    let host: HarnessTabHostView
    let controller: HarnessLinkHoverController
    let anchor: HarnessLinkHitAnchorView
    let url: URL
    let linkRect: HarnessLinkHitRect
    let linkWindowPoint: NSPoint
    let plainWindowPoint: NSPoint
  }

  private func makeRenderedMarkdownHost() throws -> RenderedFixture {
    let window = OrbeWindowFake()
    let size = NSSize(width: 800, height: 500)
    window.setContentSize(size)
    window.isKey = true
    holdUntilTestEnds(window)

    let host = HarnessTabHostView()
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    window.onDidSendPointerEvent = { [weak host] event in
      host?.handleDidSendPointerEvent(event)
    }
    let controller = host.linkHoverController
    controller.updateStreamViewportRect(CGRect(x: 0, y: 0, width: 800, height: 360))

    let url = try XCTUnwrap(URL(string: "https://github.com/nakashima-takeo/orbe/pull/685"))
    let runs = [
      HarnessMarkdownInlineRun("Open "),
      HarnessMarkdownInlineRun("PR 685", link: url),
      HarnessMarkdownInlineRun(" details here."),
    ]
    let hosting = NSHostingView(
      rootView: VStack(alignment: .leading) {
        HarnessMarkdownInlineTextView(
          runs: runs,
          baseFont: Theme.Typography.harnessMdBody,
          lineHeight: Theme.Typography.harnessMdBodyLineHeight)
      }
      .padding(24)
      .frame(width: 800, height: 360, alignment: .topLeading)
      .environment(\.harnessLinkHoverController, controller)
    )
    host.setContent(hosting)
    flush(window)
    hosting.displayIfNeeded()

    let anchor = try XCTUnwrap(findAnchor(in: host), "リンク付き段落に HarnessLinkHitAnchorView が配置される")
    pumpMain(until: { !anchor.storage.rects.isEmpty }, timeout: 3, "TextRenderer からヒット矩形が採取される")
    let linkRect = try XCTUnwrap(anchor.storage.rects.first)
    let linkLocal = NSPoint(x: linkRect.rect.midX, y: linkRect.rect.midY)
    let plainLocal = NSPoint(x: max(2, linkRect.rect.minX / 2), y: linkRect.rect.midY)
    return RenderedFixture(
      window: window,
      host: host,
      controller: controller,
      anchor: anchor,
      url: url,
      linkRect: linkRect,
      linkWindowPoint: anchor.convert(linkLocal, to: nil),
      plainWindowPoint: anchor.convert(plainLocal, to: nil))
  }

  private func assertClearTrigger(
    _ label: String,
    at point: NSPoint,
    fx: RenderedFixture,
    trigger: () throws -> Void,
    restore: () -> Void = {}
  ) throws {
    fx.window.pointer = point
    fx.window.sendEvent(try makeMouseEvent(.mouseMoved, at: point, in: fx.window))
    XCTAssertTrue(fx.controller.isHoveringLink, "前提(\(label)): ホバー成立")
    try trigger()
    XCTAssertFalse(fx.controller.isHoveringLink, "\(label) で即解除される")
    XCTAssertNil(visibleHoverText(fx.host), "\(label) でプレビューが消える")
    restore()
  }

  func findAnchor(in view: NSView) -> HarnessLinkHitAnchorView? {
    if let anchor = view as? HarnessLinkHitAnchorView { return anchor }
    for sub in view.subviews {
      if let found = findAnchor(in: sub) { return found }
    }
    return nil
  }

  func visibleHoverText(_ host: HarnessTabHostView) -> String? {
    guard let overlay = host.linkHover, !overlay.isHidden, let display = overlay.model.display
    else { return nil }
    return display.runs.map(\.text).joined()
  }

  func makeMouseEvent(
    _ type: NSEvent.EventType, at windowPoint: NSPoint, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: windowPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 0))
  }
}
