import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実アプリ同一構成（`WindowController`＋`AppShell`＋`GroupFacesView`＋`HarnessTabHostView`＋
/// 実 `NSHostingView<HarnessTabScreenView>` / `HostingScrollView` / `HarnessMarkdownView`）で、
/// 手動 `updateTrackingAreas` も手動 `host.mouseMoved` も使わず `OrbeWindow.sendEvent` だけで
/// リンクホバー 3 点（下線強調・指カーソル・左下 URL プレビュー）の成立と全解除を守る。
extension HarnessLinkHoverTests {
  /// `OrbeWindow` は既定で `acceptsMouseMovedEvents == true` であり、実アプリ同一構成で
  /// `HarnessHostingView.cursorUpdate(with:)` 直接配送・`layout()`・`beforeWaiting` RunLoop コミット後の
  /// いずれでも `SwiftUI` の I ビーム上書きを退けて指カーソルを維持し、通常文字へ移るとオブザーバーを外して
  /// `super.cursorUpdate(with:)` へ委譲する。
  func testOrbeWindowAcceptsMouseMovedAndHarnessHostingViewProtectsPointingHandCursor() throws {
    let realWindow = OrbeWindow()
    holdUntilTestEnds(realWindow)
    XCTAssertTrue(
      realWindow.acceptsMouseMovedEvents,
      "OrbeWindow は既定で acceptsMouseMovedEvents を有効化する")

    let fx = try makeRealAppHarnessFixture()
    let (window, host, controller) = (fx.window, fx.host, fx.controller)
    XCTAssertTrue(window.acceptsMouseMovedEvents, "サブクラス OrbeWindowFake でも有効である")
    XCTAssertFalse(controller.hasPostCommitCursorObserver, "非ホバー時は RunLoop オブザーバーを張らない")

    // 1. リンク上ホバー成立で post-commit オブザーバーが張られ、指カーソルになる。
    let hostingView = host.installedContentView
    let linkMove = try makeMouseEvent(.mouseMoved, at: fx.linkWindowPoint, in: window)
    NSCursor.arrow.set()
    window.pointer = fx.linkWindowPoint
    deliverMouseMovedToTrackingAreas(in: hostingView, event: linkMove)
    window.sendEvent(linkMove)
    XCTAssertTrue(controller.isHoveringLink)
    XCTAssertTrue(controller.hasPostCommitCursorObserver, "ホバー中のみ post-commit オブザーバーを張る")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    // 2. OrbeWindow.sendEvent を通らない HarnessHostingView.cursorUpdate(with:) 直接配送でも
    //    実 PointerBridge の I ビーム上書きを退けて指カーソルを維持する。
    let syntheticCursor = try makeEnterExitEvent(.cursorUpdate, at: .zero, in: window)
    NSCursor.iBeam.set()
    hostingView.cursorUpdate(with: syntheticCursor)
    XCTAssertTrue(controller.isHoveringLink)
    XCTAssertTrue(
      NSCursor.current === NSCursor.pointingHand,
      "HarnessHostingView.cursorUpdate 直接配送でも PointerBridge の I ビームへ上書きされない")

    // 3. UpdateGroup.dispatchActions() 相当の I ビーム上書き直後の layout() で即座に指カーソルへ戻す。
    NSCursor.iBeam.set()
    hostingView.layout()
    XCTAssertTrue(
      NSCursor.current === NSCursor.pointingHand,
      "HarnessHostingView.layout() 直後に指カーソルを再確定する")

    // 4. CA::Transaction 相当の I ビーム上書き直後の RunLoop 回転（order 2_000_001）で指カーソルへ戻す。
    NSCursor.iBeam.set()
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
    XCTAssertTrue(
      NSCursor.current === NSCursor.pointingHand,
      "beforeWaiting order 2_000_001 の RunLoop オブザーバーで指カーソルを再確定する")

    // 5. 通常テキストへ移動するとオブザーバーを解除し、HarnessHostingView.cursorUpdate が super へ委譲して
    //    実 PointerBridge の I ビームへ復帰する。
    let plainMove = try makeMouseEvent(.mouseMoved, at: fx.plainWindowPoint, in: window)
    window.pointer = fx.plainWindowPoint
    deliverMouseMovedToTrackingAreas(in: hostingView, event: plainMove)
    window.sendEvent(plainMove)
    XCTAssertFalse(controller.isHoveringLink)
    XCTAssertFalse(controller.hasPostCommitCursorObserver, "非ホバー遷移で RunLoop オブザーバーを解除する")
    NSCursor.pointingHand.set()
    hostingView.cursorUpdate(with: syntheticCursor)
    XCTAssertFalse(controller.isHoveringLink)
    XCTAssertTrue(
      NSCursor.current === NSCursor.iBeam,
      "非リンク通常文字上では super.cursorUpdate へ委譲して I ビームへ復帰する")
  }

  /// オフスクリーン環境で `SwiftUI.PointerBridge` へ実ポインタ位置を同期させる補助。
  private func deliverMouseMovedToTrackingAreas(in view: NSView, event: NSEvent) {
    for area in view.trackingAreas {
      if let owner = area.owner as? NSObject,
        owner.responds(to: #selector(NSResponder.mouseMoved(with:)))
      {
        owner.perform(#selector(NSResponder.mouseMoved(with:)), with: event)
      }
    }
  }

  /// 実 `OrbeWindow.sendEvent(.mouseMoved)` だけで下線強調・指カーソル・左下 URL プレビューが成立し、
  /// 合成 `.cursorUpdate`・`.mouseEntered` で維持され、リンク外・StatusRow・`.mouseExited`・
  /// `.leftMouseDragged`・実スクロールで確実に解除される。
  func testFullWindowControllerPipelineDrivesHoverViaSendEvent() throws {
    let fx = try makeRealAppHarnessFixture()
    let (window, host, controller) = (fx.window, fx.host, fx.controller)

    // 1. 実 OrbeWindow.sendEvent(.mouseMoved) のみで 3 点（下線強調・指カーソル・左下チップ）が成立する。
    NSCursor.arrow.set()
    window.pointer = fx.linkWindowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: fx.linkWindowPoint, in: window))
    XCTAssertTrue(controller.isHoveringLink, "WindowController 配線済み sendEvent(.mouseMoved) で成立する")
    XCTAssertEqual(fx.anchor.itemState.hoveredLinkGroupId, fx.linkRect.linkGroupId, "下線強調が立つ")
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "指カーソルへ切り替わる")
    XCTAssertEqual(visibleHoverText(host), fx.urlString, "左下 URL プレビューが表示される")
    XCTAssertEqual(host.linkHover?.model.corner, .bottomLeft)

    // 2. AppKit 合成 .cursorUpdate（座標 .zero）でも現在ポインタから維持されちらつかない。
    let syntheticCursor = try makeEnterExitEvent(.cursorUpdate, at: .zero, in: window)
    window.sendEvent(syntheticCursor)
    XCTAssertTrue(controller.isHoveringLink, "合成 .cursorUpdate でちらつかず維持される")
    XCTAssertEqual(fx.anchor.itemState.hoveredLinkGroupId, fx.linkRect.linkGroupId)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    // 3. リンク外（通常文字）へ移動: 既に他層が I ビームを当てていれば .arrow で潰さない。
    NSCursor.iBeam.set()
    window.pointer = fx.plainWindowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: fx.plainWindowPoint, in: window))
    XCTAssertFalse(controller.isHoveringLink)
    XCTAssertNil(fx.anchor.itemState.hoveredLinkGroupId)
    XCTAssertNil(visibleHoverText(host))
    XCTAssertTrue(NSCursor.current === NSCursor.iBeam, "通常テキスト移動時に I ビームを矢印で潰さない")

    // 4. 合成 .mouseEntered（座標 .zero）でも現在ポインタがリンク上なら成立し、
    //    StatusRow 帯へ直接飛び出すと解除かつ指カーソルを矢印へ戻す。
    window.pointer = fx.linkWindowPoint
    window.sendEvent(try makeEnterExitEvent(.mouseEntered, at: .zero, in: window))
    XCTAssertTrue(controller.isHoveringLink)
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand)

    let statusRowPoint = NSPoint(x: 200, y: window.frame.height - 16)
    window.pointer = statusRowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: statusRowPoint, in: window))
    XCTAssertFalse(controller.isHoveringLink, "StatusRow 帯への移動で解除される")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "StatusRow 空白部では指カーソルを取り残さず矢印へ戻す")

    // 5. ウィンドウ外への .mouseExited・ドラッグ・実 ClipView スクロールで確実に解除される。
    try verifyWindowExitDragAndScrollClear(in: fx)
  }

  private func verifyWindowExitDragAndScrollClear(in fx: RealAppHarnessFixture) throws {
    let (window, host, controller) = (fx.window, fx.host, fx.controller)

    // ウィンドウ外への .mouseExited: ホバーは消え、窓外ポインタ時は外部カーソルを奪わない。
    window.pointer = fx.linkWindowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: fx.linkWindowPoint, in: window))
    XCTAssertTrue(controller.isHoveringLink)
    window.pointer = NSPoint(x: -40, y: -40)
    window.sendEvent(try makeEnterExitEvent(.mouseExited, at: .zero, in: window))
    XCTAssertFalse(controller.isHoveringLink, "窓外 .mouseExited で解除される")
    XCTAssertNil(visibleHoverText(host))
    XCTAssertTrue(NSCursor.current === NSCursor.pointingHand, "窓外ポインタ時は他アプリのカーソルを上書きしない")

    // .leftMouseDragged で解除される。
    NSCursor.arrow.set()
    window.pointer = fx.linkWindowPoint
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: fx.linkWindowPoint, in: window))
    XCTAssertTrue(controller.isHoveringLink)
    window.sendEvent(try makeMouseEvent(.leftMouseDragged, at: fx.linkWindowPoint, in: window))
    XCTAssertFalse(controller.isHoveringLink, ".leftMouseDragged で解除される")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow)

    // 実 HostingClipView のスクロール通知で解除される。
    window.sendEvent(try makeMouseEvent(.mouseMoved, at: fx.linkWindowPoint, in: window))
    XCTAssertTrue(controller.isHoveringLink)
    let clipView = try XCTUnwrap(findAncestorClipView(of: fx.anchor, stopAt: host))
    NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: clipView)
    XCTAssertFalse(controller.isHoveringLink, "実 HostingClipView のスクロールで解除される")
    XCTAssertNil(visibleHoverText(host))
    XCTAssertTrue(NSCursor.current === NSCursor.arrow)
  }

  // MARK: - Full App Fixture

  private struct RealAppHarnessFixture {
    let window: OrbeWindowFake
    let wc: WindowController
    let host: HarnessTabHostView
    let controller: HarnessLinkHoverController
    let anchor: HarnessLinkHitAnchorView
    let linkRect: HarnessLinkHitRect
    let urlString: String
    let linkWindowPoint: NSPoint
    let plainWindowPoint: NSPoint
  }

  private func makeRealAppHarnessFixture() throws -> RealAppHarnessFixture {
    let urlString = "https://github.com/nakashima-takeo/orbe/pull/685"
    let conversationId = UUID()
    let cwd = TestScratch.caseDir.path
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    try seedSavedHarnessConversation(id: conversationId, cwd: cwd, urlString: urlString)
    let wsFile = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "harness-hover", rootPath: cwd, activeTab: 0,
          tabs: [.harness(cwd: cwd, conversationId: conversationId)])
      ])
    try JSONEncoder().encode(wsFile).write(to: workspacesFile())

    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isKey = true
    holdUntilTestEnds(window)
    let wc = WindowController(window: window)
    addTeardownBlock { MainActor.assumeIsolated { wc.finalizeHarnessForTermination() } }

    placeOffscreen(window)
    window.setFrame(
      NSRect(origin: Self.offscreenOrigin, size: NSSize(width: 1000, height: 700)), display: true)
    wc.dismissPalette()

    let host = try XCTUnwrap(wc.activeTab?.harnessBody?.hostView)
    let controller = host.linkHoverController
    pumpMain(
      until: {
        !controller.resolvedStreamViewportRect(in: host).isEmpty
          && (self.findAnchor(in: host)?.storage.rects.isEmpty == false)
      }, timeout: 5, "実アプリ階層でストリーム矩形とリンクヒット矩形が揃う")

    let anchor = try XCTUnwrap(findAnchor(in: host))
    let linkRect = try XCTUnwrap(
      anchor.storage.rects.first { $0.url.absoluteString == urlString })
    let linkLocal = NSPoint(x: linkRect.rect.midX, y: linkRect.rect.midY)
    let plainLocal = NSPoint(x: max(2, linkRect.rect.minX / 2), y: linkRect.rect.midY)
    return RealAppHarnessFixture(
      window: window, wc: wc, host: host, controller: controller, anchor: anchor,
      linkRect: linkRect, urlString: urlString,
      linkWindowPoint: anchor.convert(linkLocal, to: nil),
      plainWindowPoint: anchor.convert(plainLocal, to: nil))
  }

  private func seedSavedHarnessConversation(id: UUID, cwd: String, urlString: String) throws {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    let entries: [HarnessEntry] = [
      .delivered(items: [
        HarnessDeliveredItem(kind: .human, summary: "リンク確認", shown: "リンク確認")
      ]),
      .message(text: "通常テキストの後に [対象リンク](\(urlString)) を配置しています。"),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 800))),
    ]
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: UUID(), workspaceRootPath: cwd,
          title: "リンクホバー確認", createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "claude-opus-4-6", agentSessionId: "agent-s1", startSeq: 0, newEntries: entries
            )
          ])))
  }

  private func makeEnterExitEvent(
    _ type: NSEvent.EventType, at windowPoint: NSPoint, in window: NSWindow
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.enterExitEvent(
        with: type, location: windowPoint, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0,
        userData: nil))
  }

  private func findAncestorClipView(of view: NSView, stopAt root: NSView) -> NSClipView? {
    var cursor = view.superview
    while let current = cursor, current !== root {
      if let clipView = current as? NSClipView { return clipView }
      cursor = current.superview
    }
    return nil
  }
}
