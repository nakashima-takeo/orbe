import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 状態遷移時の領域別フォーカス退避（#10 `.statePanel → .live`・#22 バナーあり `.saved`/`.failed` →
/// バナーなし `.live`・一時エラーバナーの消去・#11 `reloadAll()` 子セッション消失＋非ライブ遷移でのピンポン抑止）を守る。
extension HarnessWindowFocusAndRoutingTests {
  /// `.statePanel → .stream(.live)`（#10）およびバナーあり `.stream`（`.saved` / スナップショット付き
  /// `.failed`）→ バナーなし `.live`（#22）で除去領域の `.other` のみ同期退避し `ownsKeyRouting` を保つ。
  func testStatePanelAndBannerToLiveEvacuateOnlyRemovedRegion() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeWindowController(dir: dir)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. #10: .statePanel(.dormant) の .statePanel 領域 .other → .stream(.live) 遷移。
    let tab = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    body.binding = .dormant
    XCTAssertEqual(stream.screenMode, .statePanel(.dormant))

    let panelAnchor = try awaitRegionAnchor(.statePanel, stream: stream, window: window)
    let panelOther = makeRegionOtherView(matching: panelAnchor, in: body.hostView)
    defer { panelOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(panelOther, in: body.hostView), .statePanel)
    window.makeFirstResponder(panelOther)
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    let hub1 = try startRegisteredHub(in: wc, conversationId: body.conversationId, dir: dir)
    body.attachHub(hub1)
    XCTAssertFalse(
      window.firstResponder === panelOther, ".statePanel → .live で状態パネル .other を同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting, "退避後も ownsKeyRouting を維持する")
    let composer1 = try awaitMountedComposer(stream: stream, window: window)
    pumpMain(
      until: { window.firstResponder === composer1 }, timeout: Support.timeout,
      "状態パネル退避後のライブ着地で入力欄へ移る")
    panelOther.removeFromSuperview()

    // 2. #22: .saved / スナップショット付き .failed バナーあり .stream → .live 遷移。
    let target = BannerTransitionTarget(
      wc: wc, window: window, body: body, stream: stream, hub: hub1, dir: dir)
    try verifySavedBannerToLiveEvacuation(target)
    try verifyFatalBannerToLiveEvacuation(target)
  }

  /// 親 CLI 切替失敗の一時エラーバナーを閉じると、バナー内の `.other` を同期で入力欄へ退避する。
  func testTransientHandoffErrorDismissEvacuatesBannerFocusToComposer() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, body, stream) = (env.wc, env.window, env.body, env.stream)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    stream.presentTransientHandoffError("親 CLI を切り替えられませんでした。")
    let bannerAnchor = try awaitRegionAnchor(.banner, stream: stream, window: window)
    let bannerOther = makeRegionOtherView(matching: bannerAnchor, in: body.hostView)
    defer { bannerOther.removeFromSuperview() }
    window.makeFirstResponder(bannerOther)
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(bannerOther, in: body.hostView), .banner)

    stream.clearTransientHandoffError()
    XCTAssertTrue(window.firstResponder === composer, "一時エラーを閉じると同期で入力欄へ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    // 確認カード単体表示中（選択保護で preferredRegion == .composer のまま）のバナー消滅は確認カード本体へ退避する。
    let hub = env.hub
    let selectedBanner = makeRegionOtherView(
      matching: bannerAnchor, in: body.hostView, withSelection: true)
    defer { selectedBanner.removeFromSuperview() }
    stream.presentTransientHandoffError("確認待ち中の一時エラー")
    _ = try awaitRegionAnchor(.banner, stream: stream, window: window)
    stream.focusCoordinator.preferComposer()
    window.makeFirstResponder(selectedBanner)
    hub.submitHuman("!permission banner-evac")
    _ = try Support.waitForPermission(in: hub, title: "banner-evac", sessionId: "s1")
    let dock = try awaitMountedDockFocus(stream: stream, window: window)
    XCTAssertFalse(stream.showsComposerInput)
    XCTAssertTrue(window.firstResponder === selectedBanner, "前提: 選択保護でバナー選択が保たれている")

    stream.clearTransientHandoffError()
    XCTAssertTrue(
      window.firstResponder === dock,
      "確認カード単体表示中のバナー消滅でバナー .other を確認カード本体へ同期退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  /// 全候補枯渇の停止バナーが新しい入力で自動的に消えると、バナー内の `.other` を同期で入力欄へ退避する。
  func testExhaustedStopBannerAutoClearEvacuatesBannerFocusToComposer() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: false)
    let (wc, window, body, stream, hub) = (env.wc, env.window, env.body, env.stream, env.hub)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    hub.showRootExhaustedStopBanner(
      HarnessFallbackExhaustedDetail(candidates: [
        HarnessFallbackExhaustedCandidate(
          kind: .claude, model: nil, reason: .quotaExhausted(poolLabel: nil, resetAtMs: nil))
      ]))
    XCTAssertNotNil(stream.displayedBanner, "前提: 停止バナーを出す")
    let bannerAnchor = try awaitRegionAnchor(.banner, stream: stream, window: window)
    let bannerOther = makeRegionOtherView(matching: bannerAnchor, in: body.hostView)
    defer { bannerOther.removeFromSuperview() }
    window.makeFirstResponder(bannerOther)
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(bannerOther, in: body.hostView), .banner)

    hub.submitHuman("!say resumed")
    XCTAssertNil(stream.displayedBanner, "前提: 新しい入力で停止バナーが消える")
    XCTAssertTrue(window.firstResponder === composer, "停止バナーの自動消去で同期で入力欄へ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  /// `reloadAll()` で子セッション消失を伴う非ライブ遷移が起きた際、`isLive` 確定後に退避するため
  /// `composerTextView` への一時退避ピンポンを起こさず直接 `hostView` へ退避する（#11）。
  func testReloadAllChildSessionLossWithNonLiveTransitionAvoidsComposerPingPong() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let composer = try awaitMountedComposer(stream: stream, window: window)
    let streamAnchor = try awaitRegionAnchor(.stream, stream: stream, window: window)
    let childLine = try Support.toolLine("Agent", ["role": "worker", "prompt": "!say child-ok"])
    hub.submitHuman(childLine)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    pumpMain(
      until: { stream.sessions.contains { $0.id == "s2" } }, timeout: Support.timeout)

    stream.inspectSession("s2")
    XCTAssertEqual(stream.inspectedSessionId, "s2")
    let streamOther = makeRegionOtherView(matching: streamAnchor, in: body.hostView)
    defer { streamOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(streamOther, in: body.hostView), .stream)
    window.makeFirstResponder(streamOther)
    XCTAssertTrue(body.hostView.ownsKeyRouting)

    var responderTrail: [NSResponder?] = []
    let originalHandler = window.onFirstResponderChange
    window.onFirstResponderChange = { responder in
      responderTrail.append(responder)
      originalHandler?(responder)
    }
    defer { window.onFirstResponderChange = originalHandler }

    let rootSession = try XCTUnwrap(hub.sessions.first { $0.id == "s1" })
    let s1OnlySnapshot = HarnessConversationSnapshot(
      cwd: hub.cwd,
      sessions: [
        HarnessFrozenSession(
          id: rootSession.id, seq: rootSession.seq, kind: rootSession.kind,
          parentId: rootSession.parentId, role: rootSession.role,
          roleSource: rootSession.roleSource, model: rootSession.model,
          entries: hub.entries(forSession: rootSession.id))
      ])
    body.binding = .failed("fatal-without-s2", snapshot: s1OnlySnapshot)

    XCTAssertFalse(stream.isLive)
    XCTAssertNil(stream.inspectedSessionId, "子セッション s2 消失でルートへ戻る")
    XCTAssertTrue(window.firstResponder === body.hostView, "直接 hostView へ退避する")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
    XCTAssertFalse(
      responderTrail.contains { $0 === composer },
      "非ライブ遷移時の子セッション消失で破棄予定の composerTextView へ一時退避ピンポンしない")
  }

  // MARK: - Banner Transition Helpers

  private struct BannerTransitionTarget {
    let wc: WindowController
    let window: OrbeWindowFake
    let body: HarnessTabBody
    let stream: HarnessStreamModel
    let hub: HarnessHub
    let dir: String
  }

  private func verifySavedBannerToLiveEvacuation(_ target: BannerTransitionTarget) throws {
    let (wc, window, body, stream, hub, dir) = (
      target.wc, target.window, target.body, target.stream, target.hub, target.dir
    )
    let now = Date()
    // 再開後も同じ履歴を表示し続ける（ストリームの中身は除去されない）よう、保存履歴をライブ側の履歴とそろえる。
    let saved = HarnessSavedConversation(
      id: body.conversationId.uuidString, cwd: dir, workspaceId: wc.current.id,
      workspaceRootPath: dir, title: "saved", createdAt: now, updatedAt: now, closure: nil,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: nil, agentSessionId: "a1",
          entries: hub.entries(forSession: "s1", applyingToolContents: false))
      ])

    // .saved バナーあり .stream で .banner .other → .live 遷移で同期退避＋ownsKeyRouting 維持。
    body.applySavedConversation(saved)
    XCTAssertTrue(stream.screenMode.hasBanner)
    let bannerAnchor = try awaitRegionAnchor(.banner, stream: stream, window: window)
    let bannerOther = makeRegionOtherView(matching: bannerAnchor, in: body.hostView)
    defer { bannerOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(bannerOther, in: body.hostView), .banner)
    window.makeFirstResponder(bannerOther)
    body.attachHub(hub)
    XCTAssertFalse(stream.screenMode.hasBanner, "前提: .live 遷移でバナーが消滅する")
    XCTAssertFalse(window.firstResponder === bannerOther, ".saved バナー消滅で .banner .other を退避")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
    bannerOther.removeFromSuperview()

    // 対照: .saved バナーあり .stream で .stream .other → .live 遷移では、バナーだけが消えストリームの中身は
    // 除去されないため .stream .other を壊さない。
    body.applySavedConversation(saved)
    let streamAnchor = try awaitRegionAnchor(.stream, stream: stream, window: window)
    let streamOther = makeRegionOtherView(matching: streamAnchor, in: body.hostView)
    defer { streamOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(streamOther, in: body.hostView), .stream)
    window.makeFirstResponder(streamOther)
    body.attachHub(hub)
    XCTAssertFalse(stream.screenMode.hasBanner)
    XCTAssertTrue(
      window.firstResponder === streamOther, "バナー消滅遷移でも除去されない .stream .other を壊さない")
  }

  private func verifyFatalBannerToLiveEvacuation(_ target: BannerTransitionTarget) throws {
    let (window, body, stream, hub, dir) = (
      target.window, target.body, target.stream, target.hub, target.dir
    )
    let snap = HarnessConversationSnapshot(
      cwd: dir,
      sessions: [
        HarnessFrozenSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: nil, entries: [.message(text: "frozen")])
      ])
    body.binding = .failed("fatal-banner", snapshot: snap)
    XCTAssertTrue(stream.screenMode.hasBanner)
    let bannerAnchor = try awaitRegionAnchor(.banner, stream: stream, window: window)
    let bannerOther = makeRegionOtherView(matching: bannerAnchor, in: body.hostView)
    defer { bannerOther.removeFromSuperview() }
    XCTAssertEqual(
      stream.focusCoordinator.otherResponderRegion(bannerOther, in: body.hostView), .banner)
    window.makeFirstResponder(bannerOther)
    body.attachHub(hub)
    XCTAssertFalse(stream.screenMode.hasBanner)
    XCTAssertFalse(
      window.firstResponder === bannerOther, "スナップショット付き .failed バナー消滅で .banner .other を退避")
    XCTAssertTrue(body.hostView.ownsKeyRouting)
  }

  private func startRegisteredHub(
    in wc: WindowController,
    conversationId: UUID,
    dir: String
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: conversationId.uuidString, cwd: dir,
          workspaceId: wc.current.id, workspaceRootPath: dir,
          store: wc.harnessConversationStore))
    }
  }
}
