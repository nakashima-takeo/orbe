import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerHarnessStatusTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  private func makeWorkerProvider() -> StubHarnessContextProvider {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      HarnessAgentDefinition(
        identity: HarnessAgentIdentity(name: "worker", source: .user),
        instructions: "work"))
    return provider
  }

  func restoreWorkspaces(
    _ workspaces: [WorkspaceState],
    active: Int = 0,
    isKey: Bool = true,
    global: SettingsLayer = SettingsLayer()
  ) throws -> WindowController {
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let window = OrbeWindowFake()
    window.isKey = isKey
    return WindowController(window: window)
  }

  func attachWorkerHub(
    to tab: WorkspaceTab, in wc: WindowController, workspace: Workspace
  ) throws -> HarnessHub {
    let body = try XCTUnwrap(tab.harnessBody)
    let provider = makeWorkerProvider()
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: body.conversationId.uuidString, cwd: tab.cwd, workspaceId: workspace.id,
          workspaceRootPath: workspace.rootPath, contextProvider: provider,
          store: wc.harnessConversationStore))
    }
    body.attachHub(hub)
    return hub
  }

  private func armAgentStateWait(_ wire: ControlWire, id: Int, tabId: Int) {
    wire.send([
      "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": tabId],
    ])
    wire.barrier()
  }

  private func stateEvent(_ response: [String: Any]?) -> [String: Any]? {
    (response?["result"] as? [String: Any])?["event"] as? [String: Any]
  }

  func testMultipleInquiriesAggregateAsOneTabAcrossSurfacesAndFocusRoutesToInquiry() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root))
    let harnessTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(harnessTab.harnessBody)
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)
    wc.session.select(.tab(wc.current.tabs[0]))

    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let soundsBefore = sound.played.count
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    for (id, value) in [(1, "working"), (2, "waiting")] {
      wire.send([
        "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
        "params": ["kinds": ["agent_state"], "tabId": harnessTab.id, "value": value],
      ])
    }
    wire.barrier()

    let c1 = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission inq-one"])
    let c2 = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!permission inq-two"])
    hub.submitHuman("\(c1)\n\(c2)")
    _ = try Support.waitForPermission(in: hub, title: "inq-one")
    _ = try Support.waitForPermission(in: hub, title: "inq-two")
    XCTAssertEqual(stateEvent(wire.nextResponse())?["value"] as? String, "working")
    let waitingResp = try XCTUnwrap(stateEvent(wire.nextResponse()))
    XCTAssertEqual(waitingResp["value"] as? String, "waiting")

    let waitingSeq = try XCTUnwrap(waitingResp["seq"] as? Int)
    wire.send([
      "jsonrpc": "2.0", "id": 3, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": harnessTab.id, "after": waitingSeq],
    ])
    wire.barrier()
    wc.session.attention.refresh()

    let head = try XCTUnwrap(hub.currentInquiry)
    XCTAssertEqual(sound.played.count - soundsBefore, 1, "通知音は初回 waiting エッジの 1 回のみ")
    XCTAssertEqual(AgentRollup.grandTotal(of: wc.workspaces, adding: [])["waiting"], 1, "1 タブ 1 件")
    XCTAssertEqual(wc.attentionStore.rows.count, 1, "Attention / メニューバーは 1 タブ 1 行")
    let row = try XCTUnwrap(wc.attentionStore.rows.first)
    XCTAssertEqual(row.inquirySessionId, head.sessionId)
    XCTAssertEqual(row.inquiryCount, 2)

    let streamModel = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    wc.focusAttentionRow(row)
    XCTAssertTrue(wc.activeTab === harnessTab)
    XCTAssertNil(body.pendingFocusInquirySessionId)
    XCTAssertEqual(streamModel.activeDisplayedSessionId, head.sessionId)
    let firstToken = try XCTUnwrap(streamModel.inquiryFocusRequest)
    XCTAssertEqual(firstToken.sessionId, head.sessionId)

    wc.focusAttentionRow(row)
    let secondToken = try XCTUnwrap(streamModel.inquiryFocusRequest)
    XCTAssertEqual(secondToken.sessionId, head.sessionId)
    XCTAssertGreaterThan(secondToken.serial, firstToken.serial, "再ジャンプで単調増加トークンが発行される")

    try verifyInquiryPillAndFocus(row, wc: wc, hub: hub, stream: streamModel, sound: sound)
    XCTAssertEqual(sound.played.count - soundsBefore, 1, "先頭の問い合わせが替わっても通知音は 1 回")
  }

  private func verifyInquiryPillAndFocus(
    _ row: AttentionRow, wc: WindowController, hub: HarnessHub, stream: HarnessStreamModel,
    sound: SoundPlayerFake
  ) throws {
    let answered = try XCTUnwrap(hub.currentInquiry)
    let remaining = try XCTUnwrap(hub.inquiries.first { $0.sessionId != answered.sessionId })
    guard case .permission(let permission) = remaining.kind else { return XCTFail("許可要求が必要") }
    let arrival = try XCTUnwrap(wc.attentionStore.transient)
    XCTAssertEqual(arrival.row, row)
    XCTAssertEqual(stream.activeDisplayedSessionId, answered.sessionId, "前提: 回答する側を表示中")

    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    let played = sound.played.count
    window.isKey = false
    XCTAssertNil(wc.visibleTab)
    try hub.answer(inquiryId: answered.id, with: .permission(optionId: "allow"))
    wc.session.attention.refresh()

    let pill = try XCTUnwrap(wc.attentionStore.transient)
    XCTAssertEqual(pill.row?.message, permission.title)
    XCTAssertEqual(pill.row?.inquirySessionId, remaining.sessionId)
    XCTAssertEqual(pill.row, wc.attentionStore.listRows.first)
    XCTAssertFalse(pill.retracted)
    XCTAssertEqual(sound.played.count, played)
    XCTAssertEqual(pill.arrivedAt, arrival.arrivedAt)
    XCTAssertEqual(pill.expiresAt, arrival.expiresAt)

    window.isKey = true
    wc.focusAttentionRow(row)
    XCTAssertEqual(stream.activeDisplayedSessionId, remaining.sessionId)
  }

  func testVisibleTabDoneConsumesInOrderAndBackgroundDoneNotifiesUntilViewed() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let harnessTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let soundsBefore = sound.played.count

    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    for (id, value) in [(1, "done"), (2, "idle")] {
      wire.send([
        "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
        "params": ["kinds": ["agent_state"], "tabId": harnessTab.id, "value": value],
      ])
    }
    wire.barrier()
    hub.submitHuman("!say visible-turn")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { harnessTab.agentState == "idle" }, "前面タブ done が即 idle へ消費")
    let firstEvent = try XCTUnwrap(stateEvent(wire.nextResponse()))
    let secondEvent = try XCTUnwrap(stateEvent(wire.nextResponse()))
    XCTAssertEqual(firstEvent["value"] as? String, "done", "消費前の done が先に流れる")
    XCTAssertEqual(secondEvent["value"] as? String, "idle", "消費後の idle が後に流れる")
    XCTAssertLessThan(
      try XCTUnwrap(firstEvent["seq"] as? Int), try XCTUnwrap(secondEvent["seq"] as? Int),
      "履歴は done → idle の順")
    XCTAssertEqual(sound.played.count, soundsBefore, "前面タブの done は通知音を鳴らさない")
    XCTAssertNil(wc.attentionStore.transient, "前面タブの done は②ピルを出さない")

    wc.session.select(.tab(wc.current.tabs[0]))
    let beforeBg = Support.outcomeCount(in: hub)
    hub.submitHuman("!say background-turn")
    Support.waitForOutcomes(in: hub, atLeast: beforeBg + 1)
    pumpMain(until: { harnessTab.agentState == "done" }, "背面タブ done 到達")
    wc.session.attention.refresh()
    XCTAssertEqual(sound.played.count - soundsBefore, 1, "背面タブの done は通知音を 1 回鳴らす")
    XCTAssertNotNil(wc.attentionStore.transient, "背面タブの done は②ピルを立てる")

    wc.session.select(.tab(harnessTab))
    wc.session.attention.refresh()
    XCTAssertEqual(harnessTab.agentState, "idle", "選択で done を消費する")
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true, "消費で②ピルを取り下げる")
  }

  func testUnselectedFirstInputFailureNotifiesUntilOpenedAndKeepsTheDraft() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
    ])
    defer { wc.session.finalizeHarnessForTermination() }
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let events = TabEventRecorder(wc)
    defer { events.teardown() }
    let tab = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "最初の依頼", selection: .unselected)
    ).tab
    let glyph = { wc.tabStrip(of: wc.current).cells.first { $0.tabId == tab.id }?.glyph }
    func listedState() throws -> Any {
      let tabs = try wc.session.controlListTabs(workspaceId: wc.current.id).get()
      return try XCTUnwrap(tabs.first { $0["tabId"] as? Int == tab.id }?["agentState"])
    }
    wc.session.attention.refresh()
    let row = try XCTUnwrap(wc.attentionStore.listRows.first)
    XCTAssertEqual(row.source, .tab(tab.id))
    XCTAssertEqual(row.state, "done")
    XCTAssertEqual(row.message, "接続に失敗しました")
    XCTAssertEqual(wc.attentionStore.transient?.row, row)
    XCTAssertEqual(wc.attentionStore.count, 1)
    XCTAssertEqual(AgentRollup.grandTotal(of: wc.workspaces, adding: []), ["done": 1])
    XCTAssertEqual(glyph(), .done)
    XCTAssertEqual(try listedState() as? String, "done")
    XCTAssertEqual(sound.played.map(\.event), [.done])

    wc.session.setLanguage(.en)
    wc.session.attention.refresh()
    XCTAssertEqual(wc.attentionStore.listRows.first?.message, "Connection failed")
    XCTAssertEqual(wc.attentionStore.transient?.row, wc.attentionStore.listRows.first)
    XCTAssertEqual(sound.played.map(\.event), [.done])
    XCTAssertEqual(events.take(), [.state("done", tab.id, message: row.message)])

    wc.focusAttentionRow(row)
    wc.session.attention.refresh()
    XCTAssertTrue(wc.activeTab === tab)
    XCTAssertNil(glyph())
    XCTAssertTrue(try listedState() is NSNull)
    XCTAssertEqual(AgentRollup.grandTotal(of: wc.workspaces, adding: []), [:])
    XCTAssertEqual(wc.attentionStore.count, 0)
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true)
    XCTAssertEqual(events.take(), [.state("clear", tab.id)])
    let body = try XCTUnwrap(wc.activeTab?.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    XCTAssertTrue(stream.isFreshFailure)
    XCTAssertEqual(stream.composer.draft, "最初の依頼")
  }

  func testLanguageSwitchImmediatelyReprojectsHarnessMessage() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(
      wc.session.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let harnessTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)
    wc.session.select(.tab(wc.current.tabs[0]))

    hub.submitHuman("!stop max_tokens")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { harnessTab.agentState == "done" }, "親失敗 done 到達")
    wc.session.attention.refresh()
    XCTAssertEqual(wc.attentionStore.rows.first?.message, "ターンが失敗しました")
    let arrival = try XCTUnwrap(wc.attentionStore.transient)
    XCTAssertEqual(arrival.row, wc.attentionStore.rows.first)

    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let soundsBefore = sound.played.count
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    armAgentStateWait(wire, id: 1, tabId: harnessTab.id)

    wc.showSettingsPalette()
    wc.model.settingsPalette?.onSelectLanguage(.en)
    wc.dismissPalette()
    wc.session.attention.refresh()
    wire.barrier()

    XCTAssertEqual(wc.attentionStore.rows.first?.message, "Turn failed")
    let pill = try XCTUnwrap(wc.attentionStore.transient)
    XCTAssertEqual(pill.row, wc.attentionStore.rows.first)
    XCTAssertEqual(pill.arrivedAt, arrival.arrivedAt)
    XCTAssertEqual(pill.expiresAt, arrival.expiresAt)
    XCTAssertEqual(sound.played.count, soundsBefore, "言語切替で追加通知音は鳴らない")
  }
}

extension WindowControllerHarnessStatusTests {
  func testHomeTabSyncConnectFailureDoesNotProjectStatusOrEmitAgentState() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      isKey: false)
    defer { wc.session.finalizeHarnessForTermination() }
    wc.session.switchWorkspace(to: try XCTUnwrap(wc.store.homeIndex))
    let tab = try XCTUnwrap(wc.activeTab)
    let body = try XCTUnwrap(tab.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    XCTAssertEqual(body.storageScope, .home, "前提: 未昇格の Home 固定タブ")

    let events = TabEventRecorder(wc)
    defer { events.teardown() }
    stream.composer.updateDraftFromUser("!say kept")
    stream.submitComposer()
    wc.session.attention.refresh()

    XCTAssertEqual(body.storageScope, .home)
    XCTAssertNotNil(body.connectFailure)
    XCTAssertEqual(body.failedFirstInput?.text, "!say kept")
    XCTAssertNil(tab.agentState)
    XCTAssertEqual(events.take(), [])
    XCTAssertEqual(wc.attentionStore.count, 0)
  }
}
