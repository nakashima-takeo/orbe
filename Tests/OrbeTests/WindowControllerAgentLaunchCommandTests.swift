import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// エージェントのカスタム起動コマンドに対する `WindowController` 各経路の結合検証。
/// 制御 API（`list_agents` / `config_list` / `config_set` / `resume_agent`）・休眠タブ起床時の最新 WS 設定解決・
/// `start_task`・解けた待ちの ⌘↵（`continuationBlock` / `continueWait`）・worktree パレット
/// のすべてで、PATH 未検出でも対象 workspace の実効カスタム起動コマンドが効き、別 workspace と混線しないことを固定する。
///
/// 壊れると何が起きるか: アクティブ WS と別 WS のカスタム設定が混線する、休眠タブ起床時に古い設定や素シェルで起きる、
/// `resume_agent` が別 WS の既存ライブタブを返せず失敗したり別 WS の `launchCommand` を返す、
/// PATH 未検出のカスタム設定エージェントで `start_task` や「続きから」や worktree パレットが失敗する。
///
/// 重要: 実 NSWindow に SurfaceView を接続するため libghostty ランタイムを起動する（GhosttyKit 必須）。
final class WindowControllerAgentLaunchCommandTests: OrbeTestCase {
  let wsAId = UUID()
  let wsBId = UUID()

  func launch(
    wsAOverride: SettingsLayer? = nil,
    wsBOverride: SettingsLayer? = nil,
    wsBTabs: [TabState] = []
  ) throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "ws-a", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)],
          settingsOverride: wsAOverride, id: wsAId),
        WorkspaceState(
          name: "ws-b", rootPath: "/tmp", activeTab: 0,
          tabs: wsBTabs, settingsOverride: wsBOverride, id: wsBId),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController()
  }

  private func startTask(_ wc: WindowController, _ request: TaskStartRequest) -> Result<
    [String: Any], ControlError
  > {
    var outcome: Result<Any, ControlError>?
    wc.controlStartTask(request) { outcome = $0 }
    XCTAssertTrue(waitUntil(20) { outcome != nil }, "start_task が答えない")
    switch outcome {
    case .success(let value)?: return .success(value as? [String: Any] ?? [:])
    case .failure(let error)?: return .failure(error)
    case nil: return .failure(ControlError(code: 0, message: "no answer"))
    }
  }

  /// `list_agents` / `config_list` / `config_set` が対象 WS の実効カスタム起動コマンドを解決し、
  /// `config_set` が前後スペース正規化後の値を返し構文エラー・未知 WS を拒否する。
  func testControlListConfigAndSetResolveCustomAgentPerWorkspace() throws {
    let wc = try launch()

    let setRes =
      try wc.controlConfigSet(
        key: "agent-command-codex", value: "  WSB=1 codex --no-daemon  ",
        scope: "workspace", workspaceId: wsBId
      ).get() as? [String: Any]
    XCTAssertEqual(setRes?["value"] as? String, "WSB=1 codex --no-daemon", "正規化後の値を返す")

    if case .failure(let err) = wc.controlConfigSet(
      key: "agent-command-codex", value: "if true; then codex", scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "第 2 段構文違反は -32602")
    } else {
      XCTFail("POSIX 構文違反が config_set を通過した")
    }

    let listA = try wc.controlListAgents(workspaceId: nil).get()
    XCTAssertTrue(listA.isEmpty, "アクティブ WS A には PATH 検出もカスタム設定も無い")

    let listB = try wc.controlListAgents(workspaceId: wsBId).get()
    XCTAssertEqual(listB.count, 1)
    XCTAssertEqual(listB[0]["command"] as? String, "codex")
    XCTAssertTrue(listB[0]["path"] is NSNull, "PATH 未検出カスタムは path: null")
    XCTAssertEqual(listB[0]["launchCommand"] as? String, "WSB=1 codex --no-daemon")

    if case .failure(let err) = wc.controlListAgents(workspaceId: UUID()) {
      XCTAssertEqual(err.code, -32004, "未知 WS は -32004")
    } else {
      XCTFail("未知 workspaceId で失敗しない")
    }

    let configB = try XCTUnwrap(
      try wc.controlConfigList(workspaceId: wsBId).get() as? [String: Any])
    let rows = try XCTUnwrap(configB["settings"] as? [[String: Any]])
    let defaultAgent = try XCTUnwrap(rows.first { $0["key"] as? String == "default-agent" })
    XCTAssertEqual(
      (defaultAgent["domain"] as? [String: Any])?["values"] as? [String], ["codex", "harness"],
      "config_list の default-agent 候補へ対象 WS のカスタム設定済みエージェントと harness が入る")
    let codexCmd = try XCTUnwrap(rows.first { $0["key"] as? String == "agent-command-codex" })
    XCTAssertEqual(
      (codexCmd["domain"] as? [String: Any])?["default"] as? String, "codex --no-daemon")
  }

  /// `config_list` が ACP アダプタ 3 キーに端末タブ用でなく ACP 既定コマンドと `string` 型を返し、
  /// `config_set` が前後 ASCII スペース正規化・workspace 上書き・`/bin/sh -n` 構文違反拒否（`-32602`）を行う。
  func testControlConfigListAndSetExposeHarnessAdapterCommands() throws {
    let wc = try launch()
    let expectedDefaults: [(String, String)] = [
      ("harness-adapter-command-claude", "claude-agent-acp"),
      ("harness-adapter-command-codex", "codex-acp"),
      ("harness-adapter-command-agy", "agy acp"),
    ]

    let setRes =
      try wc.controlConfigSet(
        key: "harness-adapter-command-codex", value: "  FOO=1 custom-codex-acp  ",
        scope: "workspace", workspaceId: wsBId
      ).get() as? [String: Any]
    XCTAssertEqual(setRes?["value"] as? String, "FOO=1 custom-codex-acp")

    if case .failure(let err) = wc.controlConfigSet(
      key: "harness-adapter-command-claude", value: "if true; then claude-agent-acp",
      scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "第 2 段構文違反は -32602")
    } else {
      XCTFail("POSIX 構文違反が config_set を通過した")
    }

    let configA = try XCTUnwrap(
      try wc.controlConfigList(workspaceId: wsAId).get() as? [String: Any])
    let rowsA = try XCTUnwrap(configA["settings"] as? [[String: Any]])
    for (key, expectedDefault) in expectedDefaults {
      let row = try XCTUnwrap(rowsA.first { $0["key"] as? String == key }, key)
      XCTAssertEqual(row["type"] as? String, "string", key)
      XCTAssertEqual((row["domain"] as? [String: Any])?["default"] as? String, expectedDefault, key)
    }
    let codexA = try XCTUnwrap(
      rowsA.first { $0["key"] as? String == "harness-adapter-command-codex" })
    XCTAssertTrue(codexA["value"] is NSNull, "別 workspace の上書きは ws-a へ漏れない")

    let configB = try XCTUnwrap(
      try wc.controlConfigList(workspaceId: wsBId).get() as? [String: Any])
    let rowsB = try XCTUnwrap(configB["settings"] as? [[String: Any]])
    let codexB = try XCTUnwrap(
      rowsB.first { $0["key"] as? String == "harness-adapter-command-codex" })
    XCTAssertEqual(codexB["value"] as? String, "FOO=1 custom-codex-acp")
  }

  /// `resume_agent` は全 WS 横断で既存ライブタブを先に検出し、アクティブ WS に設定が無くても
  /// そのライブタブを返し、応答の `workspaceId` と `agent` をそのライブタブ所属 WS の実効設定へ揃える。
  /// 所属 WS のカスタム解除後（再解決不能）は `path: null`・`launchCommand` なしで返す。
  func testControlResumeAgentReusesLiveTabAcrossWorkspacesWithOwningWorkspaceAgent() throws {
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandClaude] = "WSB=1 claude"
    let wc = try launch(wsBOverride: wsBOverride)

    let spawned = try wc.controlSpawnAgent(
      command: "claude", workspaceId: wsBId, cwd: nil, prompt: nil
    ).get()
    let liveTab = try XCTUnwrap(wc.controlResolveTab(spawned.tabId))
    wc.controlReportAgent(
      tab: liveTab, report: AgentHookReport(agent: "claude", state: "idle", sessionId: "s-live"))

    // アクティブ WS A は claude 未設定だが、WS B のライブタブ s-live を再利用し WS B の agent を返す。
    let reused = try wc.controlResumeAgent(
      command: "claude", sessionId: "s-live", workspaceId: nil, cwd: nil
    ).get()
    XCTAssertEqual(reused.tabId, spawned.tabId)
    XCTAssertEqual(reused.workspaceId, wsBId)
    XCTAssertEqual(reused.agent?.customCommand, "WSB=1 claude", "所属 WS B の launchCommand を返す")
    XCTAssertEqual(reused.readyAsOpened, true)

    // WS B のカスタム設定を解除しても、既存ライブタブ再利用は成立し path: null / launchCommand なしで返す。
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: NSNull(), scope: "workspace", workspaceId: wsBId
    ).get()
    let reusedUnresolved = try wc.controlResumeAgent(
      command: "claude", sessionId: "s-live", workspaceId: nil, cwd: nil
    ).get()
    XCTAssertEqual(reusedUnresolved.tabId, spawned.tabId)
    let dict = reusedUnresolved.toDict(ready: true)
    let agentDict = try XCTUnwrap(dict["agent"] as? [String: Any])
    XCTAssertTrue(agentDict["path"] is NSNull)
    XCTAssertNil(agentDict["launchCommand"])
  }

  /// 復元された休眠タブは、起床前に所属 WS のカスタム起動コマンドを変更すると、
  /// 起床時点で最新の所属 WS 実効設定（PATH 未検出でも素シェル化せず再開）で起動する。
  func testDormantTabResolvesLatestWorkspaceCustomCommandOnMaterialization() throws {
    var wsAOverride = SettingsLayer()
    wsAOverride[SettingKeys.agentCommandClaude] = "WSA=1 claude"
    let wc = try launch(
      wsAOverride: wsAOverride,
      wsBTabs: [
        TabState(
          cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: "s-dormant"),
          explicitTitle: nil)
      ])
    let dormant = try XCTUnwrap(wc.workspaces[1].tabs.first)
    XCTAssertTrue(dormant.terminalBody!.isDormant, "前提: 背景 WS B の復元タブは休眠中")

    // 起床直前に WS B のカスタム起動コマンドを設定する。
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "WSB_LATE=1 my-claude",
      scope: "workspace", workspaceId: wsBId
    ).get()

    _ = wc.controlActivateWorkspace(workspaceId: wsBId)
    let command = try XCTUnwrap(dormant.surface!.initialCommand)
    XCTAssertTrue(command.hasPrefix("/bin/sh -c -- "), command)
    XCTAssertTrue(
      command.contains("WSB_LATE=1 my-claude \"$@\"") && command.contains("--resume s-dormant"),
      "起床時点の所属 WS B の最新設定で再開し、WS A の設定とは混線しない: \(command)")
  }

  /// PATH 未検出でも対象 WS にカスタム起動コマンドがあれば、`start_task` と
  /// 解けた待ちの「続きから」（`continuationBlock` / `continueWait`）がどちらも成功し、
  /// 別 WS にしか設定が無い場合は `.agentMissing` で弾かれる。
  func testStartTaskAndWaitContinueUseTargetWorkspaceCustomLaunchCommand() throws {
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB_TASK=1 my-codex --no-daemon"
    let wc = try launch(wsBOverride: wsBOverride)
    let homeId = try XCTUnwrap(wc.store.homeWorkspaceId)
    _ = try wc.controlConfigSet(
      key: "agent-command-codex", value: "HOME_TASK=1 my-codex --no-daemon",
      scope: "workspace", workspaceId: homeId
    ).get()

    let task = try wc.taskStore.add(TaskDraft(title: "カスタム起動タスク", workspace: homeId))
    let started = try startTask(wc, TaskStartRequest(taskId: task.id, prompt: "頼み")).get()
    let agentDict = try XCTUnwrap(started["agent"] as? [String: Any])
    XCTAssertEqual(agentDict["command"] as? String, "codex")
    XCTAssertTrue(agentDict["path"] is NSNull)
    XCTAssertEqual(agentDict["launchCommand"] as? String, "HOME_TASK=1 my-codex --no-daemon")
    let startedTab = try XCTUnwrap(wc.controlResolveTab(try XCTUnwrap(started["tabId"] as? Int)))
    XCTAssertTrue(
      (startedTab.surface!.initialCommand ?? "").contains(
        "HOME_TASK=1 my-codex --no-daemon \"$@\""),
      "start_task が対象 WS のカスタム起動コマンドでタブを開く")

    // 解けた待ち: 再開先 WS A には設定が無いので .agentMissing、WS B には設定があるので再開成功。
    let dir = TestScratch.caseDir.appendingPathComponent("wait-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    func makeResolvedTask(workspace: UUID, session: String) throws -> Int {
      var draft = TaskDraft(title: "待ち \(session)", workspace: workspace)
      draft.waitingReason = "確認待ち"
      let added = try wc.taskStore.addWaiting(
        draft,
        WaitConditionRequest(
          description: "ready", command: "exit 0", everyMinutes: 10,
          deadline: Date().addingTimeInterval(3600), directory: dir.path,
          conversation: WaitConversation(command: "codex", sessionId: session, workspace: workspace)
        ))
      let now = Date()
      wc.taskStore.recordCheck(
        added.id, condition: try XCTUnwrap(added.waiting?.condition?.id),
        BackgroundRunResult(
          commandLine: "exit 0", startedAt: now, endedAt: now, ending: .exited(0),
          output: .command(stdout: .init(data: Data("ok".utf8)), stderr: .init())))
      return added.id
    }

    let missingId = try makeResolvedTask(workspace: wsAId, session: "s-miss")
    XCTAssertEqual(
      wc.continuationBlock(taskId: missingId), .agentMissing,
      "別 WS に設定があっても再開先 WS A に無ければ .agentMissing")

    let okId = try makeResolvedTask(workspace: wsBId, session: "s-ok")
    XCTAssertNil(wc.continuationBlock(taskId: okId), "再開先 WS B にカスタム設定があれば再開可能")
    XCTAssertNil(wc.continueWait(taskId: okId))
    let resumedTab = try XCTUnwrap(wc.workspaces[1].tabs.last)
    XCTAssertTrue(
      (resumedTab.surface!.initialCommand ?? "").contains("WSB_TASK=1 my-codex --no-daemon \"$@\""),
      "continueWait が再開先 WS B のカスタム起動コマンドで再開する")
  }

  /// worktree パレットの起動先（agent と shell の選択肢）は、パレットを開いた時点でアクティブな WS の実効カスタム起動
  /// コマンドで組む（別 WS の設定は混ざらない）。
  func testWorktreePaletteUsesTheOpenedWorkspaceAgents() throws {
    var wsAOverride = SettingsLayer()
    wsAOverride[SettingKeys.agentCommandAgy] = "WSA=1 agy --dangerously-skip-permissions"
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB=1 codex --no-daemon"
    let wc = try launch(wsAOverride: wsAOverride, wsBOverride: wsBOverride)

    wc.showWorktreePalette()

    XCTAssertEqual(
      try XCTUnwrap(wc.model.worktreePalette).targets,
      [
        .agent(
          .cli(
            ResolvedAgent(
              command: "agy",
              source: .custom(
                command: "WSA=1 agy --dangerously-skip-permissions", detectedPath: nil)))),
        .agent(.harness),
        .shell,
      ])
  }
}
