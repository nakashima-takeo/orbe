import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessWindowFocusAndRoutingTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  func testFourRegionFirstResponderSyncTabCyclingAndIMEProtectionThroughWindowGate() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, window, _, body, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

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
      "Agent", ["agent": "worker", "prompt": "!permission gate-tab"])
    hub.submitHuman("\(askLine)\n\(permLine)")
    pumpMain(
      until: { stream.inquiries.count == 2 && stream.inquiryDock.activeInquiry != nil },
      timeout: Support.timeout, "2 件の問い合わせ到着")

    stream.inquiryDock.selectSingleOption(at: 1, focusOtherIfSelected: false)
    let views = try awaitFourRegionViews(stream: stream, window: window)

    verifyFourRegionFirstResponderSync(
      wc: wc, window: window, host: env.host, stream: stream, views: views)
    let composer = try verifyTabAndBacktabSingleGateCycling(
      window: window, stream: stream, views: views)
    try verifyIMECompositionProtectsAllSingleGateKeys(
      window: window, stream: stream, hub: hub, composer: composer)
  }

  func testLiveLandingRespectsOwnsKeyRoutingAndDetachClearsFocusTargetAndTimers() throws {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeWindowController(dir: dir)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    try verifyLiveLandingBlockedDuringOverlayAndUnfocusedHost(wc: wc, window: window, dir: dir)

    let tab2 = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body2 = try XCTUnwrap(tab2.harnessBody)
    let host2 = try XCTUnwrap(wc.harnessHost(of: body2))
    let stream2 = try XCTUnwrap(host2.streamModel)
    let connectGate = AsyncGate()
    defer { connectGate.release() }
    body2.beginConnectTask(pendingFirstInput: .composer("接続完了で送る依頼")) { _ in
      Task { _ = await connectGate.wait(resumeOnCancel: true) }
    }
    XCTAssertFalse(stream2.canCompose, "前提: 初回接続中は入力できない")
    flush(window)
    window.makeFirstResponder(host2)
    XCTAssertTrue(host2.ownsKeyRouting)
    XCTAssertTrue(window.firstResponder === host2)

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

    _ = stream2.composer.handleEscape(for: .interrupt)
    XCTAssertEqual(stream2.composer.armedEscape, .interrupt)
    _ = try wc.session.controlCloseTab(tabId: tab2.id).get()
    XCTAssertNil(host2.focusTarget, "閉鎖時に focusTarget を解放する")
    XCTAssertNil(stream2.composer.armedEscape, "閉鎖時に中断タイマーを解除する")
  }

  private func verifyLiveLandingBlockedDuringOverlayAndUnfocusedHost(
    wc: WindowController,
    window: OrbeWindowFake,
    dir: String
  ) throws {
    let tab1 = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body1 = try XCTUnwrap(tab1.harnessBody)
    let host1 = try XCTUnwrap(wc.harnessHost(of: body1))
    let stream1 = try XCTUnwrap(host1.streamModel)
    flush(window)
    wc.showHelp()
    XCTAssertFalse(host1.ownsKeyRouting)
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

    let tabRename = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let bodyRename = try XCTUnwrap(tabRename.harnessBody)
    let hostRename = try XCTUnwrap(wc.harnessHost(of: bodyRename))
    let streamRename = try XCTUnwrap(hostRename.streamModel)
    flush(window)
    wc.beginTabRename()
    pumpMain(
      until: { window.firstResponder is NSTextView && !hostRename.focusIsInside },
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

  struct LiveHarnessWindow {
    let wc: WindowController
    let window: OrbeWindowFake
    let tab: WorkspaceTab
    let body: HarnessTabBody
    let host: HarnessTabHostView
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
    let opened = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 0, cwd: dir, selects: true))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    tab.harnessBody?.cancelResumeTask()
    return tab
  }

  func makeLiveHarnessWindow(withWorkerAgent: Bool) throws -> LiveHarnessWindow {
    let dir = TestScratch.caseDir.path
    let (wc, window) = try makeWindowController(dir: dir)
    let tab = try openUnconnectedHarnessTab(in: wc, dir: dir)
    let body = try XCTUnwrap(tab.harnessBody)
    let host = try XCTUnwrap(wc.harnessHost(of: body))
    let stream = try XCTUnwrap(host.streamModel)
    let provider = StubHarnessContextProvider()
    if withWorkerAgent {
      provider.registerAgent(
        HarnessAgentDefinition(
          identity: HarnessAgentIdentity(name: "worker", source: .user),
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
      wc: wc, window: window, tab: tab, body: body, host: host, stream: stream, hub: hub)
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

    window.makeFirstResponder(views.composer)
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .composer)
    wc.session.select(.tab(wc.current.tabs[0]))
    XCTAssertEqual(stream.focusCoordinator.activeFocus, .none, "背面化で activeFocus が張り付かない")
    wc.session.select(.tab(wc.current.tabs[1]))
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

    window.makeFirstResponder(views.composer)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, firstId)
    deliverKeyDown(tabKey, to: window)
    XCTAssertTrue(window.firstResponder === views.dock, "入力欄から Tab で確認ドックへ移る")
    XCTAssertFalse(stream.showsComposerInput, "空の入力欄から Tab で移ると入力欄を畳む")

    deliverKeyDown(tabKey, to: window)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, secondId, "Tab で次の問い合わせへ巡回")
    XCTAssertTrue(window.firstResponder === views.dock)
    deliverKeyDown(backtabKey, to: window)
    XCTAssertEqual(stream.inquiryDock.activeInquiryId, firstId, "⇧Tab で前の問い合わせへ巡回")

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

    hub.submitHuman("!hang")
    pumpMain(until: { hub.hasRunningTurn && stream.hasRunningTurn }, timeout: Support.timeout)
    activeComposer.string = ""
    activeComposer.setSelectedRange(NSRange(location: 0, length: 0))
    markIn(activeComposer)
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertNil(stream.composer.armedEscape, "変換中の Esc は中断アームしない")
    XCTAssertTrue(hub.hasRunningTurn)
    markIn(activeComposer)
    deliverKeyDown(NSEvent.key("c", .control), to: window)
    XCTAssertNil(hub.sessionById["s1"]?.turn?.cancelled, "変換中の ⌃C は会話を中断しない")

    activeComposer.unmarkText()
    activeComposer.string = ""
    activeComposer.setSelectedRange(NSRange(location: 0, length: 0))
    deliverKeyDown(NSEvent.key("\u{1b}", []), to: window)
    XCTAssertEqual(stream.composer.armedEscape, .interrupt, "対照: 非変換の Esc は中断アームする")
    deliverKeyDown(NSEvent.key("c", .control), to: window)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "対照: 非変換の ⌃C は中断する")
    stream.composer.updateDraftFromUser("")
  }
}
