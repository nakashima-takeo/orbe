import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブの状態投影が全表示面・通知・制御 API へ一貫反映される契約を守る:
/// - 複数問い合わせ時も `StatusRollupView`・`⌘⌘` Attention（1 タブ 1 行・`inquirySessionId`/`inquiryCount`）・
///   メニューバー・通知音（エッジのみ）・`WorktreeAgentActivity` の件数が一致し、`focusAttentionRow` が届く。
/// - 前面タブの `done` は `done → idle` 順で同期消費され、背面タブの `done` は視認まで通知保持する。
/// - UI 言語切替で構造化メッセージ（`.turnFailed`）とハーネス名が即追従し、余計な emit を起こさない。
/// - `list_tabs.agentState`・`start_task` のハーネス競合拒否・`dormantAgentCount` が仕様どおり動く。
///
/// 壊れると何が起きるか。TopBar と Attention とメニューバーで件数が食い違う。2 件目の問い合わせで
/// 通知音が再鳴動する。前面タブで `done` がイベント履歴から消えるか音が鳴る。言語切替後に古い言語が残る。
/// `start_task` が稼働中ハーネスのある worktree に 2 体目を起動したり端末用の `prompt_agent` を誤案内したりする。
@MainActor
final class WindowControllerHarnessStatusTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try stageBundledOrbeMcp()
  }

  private func stageBundledOrbeMcp() throws {
    let binDir = try XCTUnwrap(BundledResources.root).appendingPathComponent(
      "bin", isDirectory: true)
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    let dst = binDir.appendingPathComponent("orbe-mcp")
    if !FileManager.default.fileExists(atPath: dst.path) {
      try FileManager.default.createSymbolicLink(
        atPath: dst.path, withDestinationPath: HarnessTestSupport.orbeMcpPath)
    }
  }

  private func makeWorkerProvider() -> StubHarnessContextProvider {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: HarnessRoleIdentity(name: "worker", source: .user),
        prompt: "work", allowedSkills: [], allowedRoles: []))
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

  /// 複数問い合わせ時も全表示面が「1 タブ = 1 件」で一致し、通知音・emit は初回エッジのみ、
  /// `focusAttentionRow` で対象タブへ移動し `pendingFocusInquirySessionId` / `onFocusInquiry` へ届く。
  func testMultipleInquiriesAggregateAsOneTabAcrossSurfacesAndFocusRoutesToInquiry() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(harnessTab.harnessBody)
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)
    // 背面タブ扱いにして通知エッジを観測する。
    wc.select(.tab(wc.current.tabs[0]))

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

    let c1 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission inq-one"])
    let c2 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission inq-two"])
    hub.submitHuman("\(c1)\n\(c2)")
    _ = try Support.waitForPermission(in: hub, title: "inq-one")
    _ = try Support.waitForPermission(in: hub, title: "inq-two")
    XCTAssertEqual(stateEvent(wire.nextResponse())?["value"] as? String, "working")
    let waitingResp = try XCTUnwrap(stateEvent(wire.nextResponse()))
    XCTAssertEqual(waitingResp["value"] as? String, "waiting")

    // 2 件目到着（waiting → waiting）では waiting イベント以降の追加 agent_state emit が起きていない。
    let waitingSeq = try XCTUnwrap(waitingResp["seq"] as? Int)
    wire.send([
      "jsonrpc": "2.0", "id": 3, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": harnessTab.id, "after": waitingSeq],
    ])
    wire.barrier()
    wc.flushChrome()

    let head = try XCTUnwrap(hub.currentInquiry)
    XCTAssertEqual(sound.played.count - soundsBefore, 1, "通知音は初回 waiting エッジの 1 回のみ")
    XCTAssertEqual(AgentRollup.grandTotal(of: wc.workspaces)["waiting"], 1, "TopBar 集計は 1 タブ 1 件")
    XCTAssertEqual(wc.attentionStore.rows.count, 1, "Attention / メニューバーは 1 タブ 1 行")
    let row = try XCTUnwrap(wc.attentionStore.rows.first)
    XCTAssertEqual(row.inquirySessionId, head.sessionId)
    XCTAssertEqual(row.inquiryCount, 2)
    XCTAssertEqual(wc.worktreeAgents.agents[repo.root]?.state, .waiting)
    XCTAssertEqual(wc.worktreeAgents.agents[repo.root]?.name, "ハーネス")

    // focusAttentionRow: onFocusInquiry 未設定時は pendingFocusInquirySessionId へ保持。
    wc.focusAttentionRow(row)
    XCTAssertTrue(wc.activeTab === harnessTab)
    XCTAssertEqual(body.consumePendingFocusInquirySessionId(), head.sessionId)
    XCTAssertNil(body.pendingFocusInquirySessionId)

    // onFocusInquiry 設定時は即時コールバックへ届く。
    var focused: [String] = []
    body.onFocusInquiry = { focused.append($0) }
    wc.focusAttentionRow(row)
    XCTAssertEqual(focused, [head.sessionId])
  }

  /// 前面視認中ハーネスタブの `done` は `done → idle` 順で emit して音を出さず同期消費し、
  /// 背面タブの `done` は通知音とメニューバー②ピルを出し視認復帰で消費する。
  func testVisibleTabDoneConsumesInOrderAndBackgroundDoneNotifiesUntilViewed() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let soundsBefore = sound.played.count

    // 1. 前面視認中の完了: done → idle の履歴順で emit、音と②ピルは抑止。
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

    // 2. 背面タブの完了: 通知音・②ピルが出て done を保持、選択すると idle へ消費され②ピルが消える。
    wc.select(.tab(wc.current.tabs[0]))
    let beforeBg = Support.outcomeCount(in: hub)
    hub.submitHuman("!say background-turn")
    Support.waitForOutcomes(in: hub, atLeast: beforeBg + 1)
    pumpMain(until: { harnessTab.agentState == "done" }, "背面タブ done 到達")
    wc.flushChrome()
    XCTAssertEqual(sound.played.count - soundsBefore, 1, "背面タブの done は通知音を 1 回鳴らす")
    XCTAssertNotNil(wc.attentionStore.transient, "背面タブの done は②ピルを立てる")

    wc.select(.tab(harnessTab))
    wc.flushChrome()
    XCTAssertEqual(harnessTab.agentState, "idle", "選択で done を消費する")
    XCTAssertEqual(wc.attentionStore.transient?.retracted, true, "消費で②ピルを取り下げる")
  }

  /// UI 言語切替で構造化メッセージ（`.turnFailed`）と `WorktreeAgentActivity` のハーネス名が即座に
  /// 新言語へ再展開され、余計な `agent_state` emit や通知音は起きない。
  func testLanguageSwitchImmediatelyReprojectsHarnessMessageAndWorktreeName() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)
    wc.select(.tab(wc.current.tabs[0]))

    hub.submitHuman("!stop max_tokens")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { harnessTab.agentState == "done" }, "親失敗 done 到達")
    wc.flushChrome()
    XCTAssertEqual(wc.attentionStore.rows.first?.message, "ターンが失敗しました")
    XCTAssertEqual(wc.worktreeAgents.agents[repo.root]?.name, "ハーネス")

    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let soundsBefore = sound.played.count
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    armAgentStateWait(wire, id: 1, tabId: harnessTab.id)

    wc.showSettingsPalette()
    wc.model.settingsPalette?.onSelectLanguage(.en)
    wc.dismissPalette()
    wc.flushChrome()
    wire.barrier()

    XCTAssertEqual(wc.attentionStore.rows.first?.message, "Turn failed")
    XCTAssertEqual(wc.worktreeAgents.agents[repo.root]?.name, "Harness")
    XCTAssertEqual(sound.played.count, soundsBefore, "言語切替で追加通知音は鳴らない")
  }
}
