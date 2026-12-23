import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブの実 `firstResponder` 4 域分離同期（`OrbeWindow.onFirstResponderChange` →
/// `HarnessFocusCoordinator`）、主窓 `onKeyDown` 単一関門での `Tab` / `⇧Tab` 巡回・IME 変換中保護、
/// `ownsKeyRouting` 条件着地、接続完了時自動着地、および閉鎖時フック／タイマー解放を守る。
///
/// 壊れると何が起きるか。確認ドックと入力欄のフォーカス状態が張り付いてキー入力が別域へ漏れる。
/// AppKit のキービュー循環が `Tab` / `⇧Tab` を横取りして確認ドック往復や複数問い合わせ巡回が動かなくなる。
/// 日本語 IME 変換中に `Enter`・`Esc`・`Tab`・`⌥↑↓`・`⌃O`・`⌃C` が誤発火する。
/// 他面やオーバーレイ表示中に接続完了でフォーカスが奪われる。
@MainActor
final class HarnessWindowFocusAndRoutingTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  /// 4 域 `firstResponder` の単一同期、非前面タブの焦点クリア、`Tab` / `⇧Tab` の単一関門巡回
  /// （入力欄↔ドック・複数問い合わせ前後巡回・その他欄→ドック・補完 `Tab` 展開）、および
  /// IME 変換中の全ローカルキー保護を実 `WindowController` + `OrbeWindowFake` で検証する。
  func testFourRegionFirstResponderSyncTabCyclingAndIMEProtectionThroughWindowGate() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 2 件の問い合わせ（質問＋許可）を実ハブに並べて全 4 域ビューを実窓上にマウントする。
    let askLine = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "選択してください", "header": "確認",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    let permLine = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission gate-tab"])
    hub.submitHuman("\(askLine)\n\(permLine)")
    pumpMain(
      until: { stream.inquiries.count == 2 && stream.inquiryDock.activeInquiry != nil },
      timeout: Support.timeout, "2 件の問い合わせ到着")

    // 「その他」欄を表示させて 4 域すべての実 NSView が登録されるまで描画更新を回す。
    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    let views = try awaitFourRegionViews(stream: stream, window: window)

    verifyFourRegionFirstResponderSync(
      wc: wc, window: window, host: body.hostView, stream: stream, views: views)
    let composer = try verifyTabAndBacktabSingleGateCycling(
      window: window, stream: stream, views: views)
    try verifyIMECompositionProtectsAllSingleGateKeys(
      window: window, stream: stream, hub: hub, composer: composer)
  }

  /// 接続完了（初回接続中 → `.live`）は `ownsKeyRouting && firstResponder === hostView` のときのみ
  /// 入力欄へ自動着地し、オーバーレイ表示中・非焦点状態（タブ改名欄焦点中）は焦点を奪わない。
  /// タブ閉鎖時は `focusTarget` と中断アームタイマーが確実に解放される。
  func testLiveLandingRespectsOwnsKeyRoutingAndDetachClearsFocusTargetAndTimers() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeWindowController(dir: dir)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    try verifyLiveLandingBlockedDuringOverlayAndUnfocusedHost(wc: wc, window: window, dir: dir)

    // 2. 前面＋hostView 焦点中の接続完了（初回接続中 → .live の入力可能化）は入力欄へ自動着地する。
    let tab2 = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body2 = try XCTUnwrap(tab2.harnessBody)
    let stream2 = try XCTUnwrap(body2.hostView.streamModel)
    let connectGate = AsyncGate()
    defer { connectGate.release() }
    body2.beginConnectTask(pendingFirstInput: .composer("接続完了で送る依頼")) { _ in
      Task { _ = await connectGate.wait(resumeOnCancel: true) }
    }
    XCTAssertFalse(stream2.canCompose, "前提: 初回接続中は入力できない")
    flush(window)
    window.makeFirstResponder(body2.hostView)
    XCTAssertTrue(body2.hostView.ownsKeyRouting)
    XCTAssertTrue(window.firstResponder === body2.hostView)

    let hub2 = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body2.conversationId.uuidString, cwd: dir,
          workspaceId: wc.current.id, workspaceRootPath: dir,
          store: wc.harnessConversationStore))
    }
    body2.attachHub(hub2)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream2.focusCoordinator.composerTextView != nil
          && window.firstResponder === stream2.focusCoordinator.composerTextView
      },
      timeout: Support.timeout,
      "ownsKeyRouting && firstResponder === hostView の接続完了で入力欄へ自動着地する")
    XCTAssertEqual(
      stream2.focusCoordinator.composerTextView?.isEditable, true,
      "入力不可から入力可へ変わった入力欄は、着地の時点で編集可能になっている")

    // 3. detachForClose で focusTarget と中断アームタイマーが解放される。
    _ = stream2.composer.handleInterruptEscape()
    XCTAssertTrue(stream2.composer.isInterruptArmed)
    body2.detachForClose()
    XCTAssertNil(body2.hostView.focusTarget, "閉鎖時に focusTarget を解放する")
    XCTAssertFalse(stream2.composer.isInterruptArmed, "閉鎖時に中断タイマーを解除する")
  }

  private func verifyLiveLandingBlockedDuringOverlayAndUnfocusedHost(
    wc: WindowController,
    window: OrbeWindowFake,
    dir: String
  ) throws {
    // 1. オーバーレイ表示中の接続完了は遅延着地発火後も焦点を奪わない。
    let tab1 = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body1 = try XCTUnwrap(tab1.harnessBody)
    let stream1 = try XCTUnwrap(body1.hostView.streamModel)
    flush(window)
    wc.showHelp()
    XCTAssertFalse(body1.hostView.ownsKeyRouting)
    let hub1 = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body1.conversationId.uuidString, cwd: dir,
          workspaceId: wc.current.id, workspaceRootPath: dir,
          store: wc.harnessConversationStore))
    }
    body1.attachHub(hub1)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream1.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout, "オーバーレイ背後の composer がマウントされる")
    nextTurn()
    XCTAssertFalse(
      window.firstResponder === stream1.focusCoordinator.composerTextView,
      "オーバーレイ表示中の接続完了では遅延マウント着地後も入力欄へ焦点を奪わない")
    wc.dismissHelp()
    flush(window)

    // 1b. overlay == .none でもタブ改名欄へ焦点がある状態での接続完了は焦点を奪わない。
    let tabRename = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let bodyRename = try XCTUnwrap(tabRename.harnessBody)
    let streamRename = try XCTUnwrap(bodyRename.hostView.streamModel)
    flush(window)
    wc.beginTabRename()
    pumpMain(
      until: { window.firstResponder is NSTextView && !bodyRename.hostView.focusIsInside },
      timeout: Support.timeout, "前提: タブ改名欄へ焦点がある")
    let renameEditor = try XCTUnwrap(window.firstResponder)
    let hubRename = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: bodyRename.conversationId.uuidString, cwd: dir,
          workspaceId: wc.current.id, workspaceRootPath: dir,
          store: wc.harnessConversationStore))
    }
    bodyRename.attachHub(hubRename)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return streamRename.focusCoordinator.composerTextView?.window != nil
      },
      timeout: Support.timeout, "タブ改名中の composer がマウントされる")
    nextTurn()
    XCTAssertFalse(
      window.firstResponder === streamRename.focusCoordinator.composerTextView,
      "タブ改名欄焦点中の接続完了では入力欄へ焦点を奪わない")
    XCTAssertTrue(window.firstResponder === renameEditor, "改名欄の焦点が保たれる")
    wc.statusModel.onCancelRename()
    flush(window)
  }

  // MARK: - Shared Helpers

  struct LiveHarnessWindow {
    let wc: WindowController
    let window: OrbeWindowFake
    let tab: WorkspaceTab
    let body: HarnessTabBody
    let stream: HarnessStreamModel
    let hub: HarnessHub
  }

  struct FourRegionViews {
    let composer: MessageTextView
    let dock: HarnessInquiryFocusView
    let dockOther: MessageTextView
  }

  func makeWindowController(dir: String) throws -> (WindowController, OrbeWindowFake) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: [.terminal(cwd: dir)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.isKey = true
    let wc = WindowController(window: window)
    return (wc, window)
  }

  func openUnconnectedHarnessTab(in wc: WindowController, dir: String) throws -> WorkspaceTab {
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    tab.harnessBody?.cancelResumeTask()
    return tab
  }

  func makeLiveHarnessWindow(withWorkerRole: Bool) throws -> LiveHarnessWindow {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeWindowController(dir: dir)
    let tab = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    let provider = StubHarnessContextProvider()
    if withWorkerRole {
      provider.registerRole(
        HarnessRoleDefinition(
          identity: HarnessRoleIdentity(name: "worker", source: .user),
          instructions: "work"))
    }
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: dir,
          workspaceId: wc.current.id, workspaceRootPath: dir,
          contextProvider: provider, store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    flush(window)
    return LiveHarnessWindow(
      wc: wc, window: window, tab: tab, body: body, stream: stream, hub: hub)
  }
}

extension HarnessWindowFocusAndRoutingTests {
  private func verifyFourRegionFirstResponderSync(
    wc: WindowController,
    window: OrbeWindowFake,
    host: HarnessTabHostView,
    stream: HarnessStreamModel,
    views: FourRegionViews
  ) {
    // 4 域往復中に空の最小入力欄が自動折りたたみされないよう下書きを置く。
    stream.composer.updateDraftFromUser("keep")
    defer { stream.composer.updateDraftFromUser("") }
    window.makeFirstResponder(views.composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)
    window.makeFirstResponder(views.dock)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dock)
    window.makeFirstResponder(views.dockOther)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .dockOther)
    window.makeFirstResponder(host)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none)

    // 別タブへ切り替えると前面でなくなったハーネスタブの activeFocus が .none へ落ちる。
    window.makeFirstResponder(views.composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)
    wc.select(.tab(wc.current.tabs[0]))
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "背面化で activeFocus が張り付かない")
    wc.select(.tab(wc.current.tabs[1]))
    flush(window)
  }

  private func verifyTabAndBacktabSingleGateCycling(
    window: OrbeWindowFake,
    stream: HarnessStreamModel,
    views: FourRegionViews
  ) throws -> MessageTextView {
    let tabKey = NSEvent.key("\t", [])
    let backtabKey = NSEvent.key("\u{19}", .shift)
    let firstId = stream.inquiries[0].id
    let secondId = stream.inquiries[1].id

    // 入力欄（補完閉）→ Tab → 確認ドックへ遷移（AppKit キービュー循環に奪われない）。
    window.makeFirstResponder(views.composer)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, firstId)
    deliverKeyDown(tabKey, to: window)
    XCTAssertTrue(window.firstResponder === views.dock, "入力欄から Tab で確認ドックへ移る")
    XCTAssertFalse(stream.showsComposerInput, "空の入力欄から Tab で移ると入力欄を畳む")

    // 複数問い合わせ: ドックで Tab / ⇧Tab が問い合わせを前後巡回する。
    deliverKeyDown(tabKey, to: window)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, secondId, "Tab で次の問い合わせへ巡回")
    XCTAssertTrue(window.firstResponder === views.dock)
    deliverKeyDown(backtabKey, to: window)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, firstId, "⇧Tab で前の問い合わせへ巡回")

    // その他欄焦点中（複数問い合わせ）: q1 復帰後の再マウントを待って Tab で巡回＋dockFocusView へ戻る。
    flush(window)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockOtherTextView?.window != nil
      },
      timeout: Support.timeout)
    XCTAssertTrue(
      window.makeFirstResponder(try XCTUnwrap(stream.focusCoordinator.dockOtherTextView)))
    deliverKeyDown(tabKey, to: window)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, secondId)
    XCTAssertTrue(window.firstResponder === views.dock, "その他欄の Tab でドック選択域へ戻る")
    deliverKeyDown(backtabKey, to: window)

    // 確認カード単体で最小入力欄が畳まれている状態から最小入力欄を展開すると、/model は補完から除外される。
    XCTAssertFalse(stream.showsComposerInput)
    expandMinimalComposerDuringInquiry("draft", stream: stream)
    let composer = try awaitComposerLanding(
      stream: stream, window: window, "確認待ち中の最小入力欄へ着地する")
    stream.composer.updateDraftFromUser("/mo")
    XCTAssertFalse(
      stream.composer.slashCandidates.contains { $0.name == "model" },
      "確認待ち中の最小入力欄では /model を `/` 補完候補に出さない")
    stream.composer.updateDraftFromUser("")
    flush(window)
    return composer
  }

  private func verifyIMECompositionProtectsAllSingleGateKeys(
    window: OrbeWindowFake,
    stream: HarnessStreamModel,
    hub: HarnessHub,
    composer: MessageTextView
  ) throws {
    let down = String(UnicodeScalar(NSEvent.SpecialKey.downArrow.rawValue)!)
    window.makeFirstResponder(composer)
    let markIn: (MessageTextView) -> Void = { target in
      target.setMarkedText(
        "へんかん", selectedRange: NSRange(location: 4, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(target.hasMarkedText())
    }
    let expandBefore = stream.expandAllLogs
    let inquiryBefore = stream.inquiryDock.activeInquiryId
    let scrollBefore = stream.sessionStates["s1"]?.scrollRequest
    for event in [NSEvent.key("\t", []), NSEvent.key(down, .option), NSEvent.key("o", .control)] {
      markIn(composer)
      deliverKeyDown(event, to: window)
      XCTAssertTrue(window.firstResponder === composer, "変換中はフォーカスが入力欄から動かない")
      XCTAssertEqual(stream.expandAllLogs, expandBefore, "変換中は ⌃O を誤発火させない")
      XCTAssertEqual(stream.inquiryDock.activeInquiryId, inquiryBefore, "変換中はドックを動かさない")
      XCTAssertEqual(
        stream.sessionStates["s1"]?.scrollRequest, scrollBefore, "変換中は ⌥↓ を誤発火させない")
    }

    // 確認待ち解消後の通常入力欄では /model が `/` 補完へ復帰し、実窓単一関門の Tab で展開できる。
    _ = hub.interrupt()
    pumpMain(until: { !hub.hasRunningTurn && stream.inquiries.isEmpty }, timeout: Support.timeout)
    let activeComposer = try awaitMountedComposer(stream: stream, window: window)
    window.makeFirstResponder(activeComposer)
    stream.composer.updateDraftFromUser("/mo")
    XCTAssertEqual(stream.composer.slashCandidates.first?.name, "model")
    deliverKeyDown(NSEvent.key("\t", []), to: window)
    XCTAssertEqual(stream.composer.draft, "/model ", "通常時は実窓単一関門の Tab で `/` 補完を展開する")
    stream.composer.updateDraftFromUser("")
    flush(window)

    // Esc・⌃C はドック非展開かつ稼働中ターン（非変換なら発火する条件）で IME 保護を検証する。
    hub.submitHuman("!hang")
    pumpMain(until: { hub.hasRunningTurn && stream.hasRunningTurn }, timeout: Support.timeout)
    activeComposer.string = ""
    activeComposer.setSelectedRange(NSRange(location: 0, length: 0))
    markIn(activeComposer)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertFalse(stream.composer.isInterruptArmed, "変換中の Esc は中断アームしない")
    XCTAssertTrue(hub.hasRunningTurn)
    markIn(activeComposer)
    deliverKeyDown(NSEvent.key("c", .control), to: window)
    XCTAssertNil(hub.sessionById["s1"]?.turn?.cancelled, "変換中の ⌃C は会話を中断しない")

    // 対照: 非変換に戻すと同条件で Esc アームと ⌃C 即中断が発火する。
    activeComposer.unmarkText()
    activeComposer.string = ""
    activeComposer.setSelectedRange(NSRange(location: 0, length: 0))
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertTrue(stream.composer.isInterruptArmed, "対照: 非変換の Esc は中断アームする")
    deliverKeyDown(NSEvent.key("c", .control), to: window)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "対照: 非変換の ⌃C は中断する")
    stream.composer.updateDraftFromUser("")
  }
}
