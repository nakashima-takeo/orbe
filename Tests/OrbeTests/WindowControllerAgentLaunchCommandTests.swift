import AppKit
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerAgentLaunchCommandTests: OrbeTestCase {
  let wsAId = UUID()
  let wsBId = UUID()

  func launch(
    wsAOverride: SettingsLayer? = nil,
    wsBOverride: SettingsLayer? = nil,
    wsBTabs: [TabState] = [],
    terminals: any TabTerminals = TabTerminalsFactory.make()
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
    return WindowController(terminals: terminals)
  }

  func testControlListConfigAndSetResolveCustomAgentPerWorkspace() throws {
    let wc = try launch()

    let setRes =
      try wc.session.controlConfigSet(
        key: "agent-command-codex", value: "  WSB=1 codex --no-daemon  ",
        scope: "workspace", workspaceId: wsBId
      ).get() as? [String: Any]
    XCTAssertEqual(setRes?["value"] as? String, "WSB=1 codex --no-daemon", "正規化後の値を返す")

    if case .failure(let err) = wc.session.controlConfigSet(
      key: "agent-command-codex", value: "if true; then codex", scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "第 2 段構文違反は -32602")
    } else {
      XCTFail("POSIX 構文違反が config_set を通過した")
    }

    let listA = try wc.session.controlListAgents(workspaceId: nil).get()
    XCTAssertTrue(listA.isEmpty, "アクティブ WS A には PATH 検出もカスタム設定も無い")

    let listB = try wc.session.controlListAgents(workspaceId: wsBId).get()
    XCTAssertEqual(listB.count, 1)
    XCTAssertEqual(listB[0]["command"] as? String, "codex")
    XCTAssertTrue(listB[0]["path"] is NSNull, "PATH 未検出カスタムは path: null")
    XCTAssertEqual(listB[0]["launchCommand"] as? String, "WSB=1 codex --no-daemon")

    if case .failure(let err) = wc.session.controlListAgents(workspaceId: UUID()) {
      XCTAssertEqual(err.code, -32004, "未知 WS は -32004")
    } else {
      XCTFail("未知 workspaceId で失敗しない")
    }

    let configB = try XCTUnwrap(
      try wc.session.controlConfigList(workspaceId: wsBId).get() as? [String: Any])
    let rows = try XCTUnwrap(configB["settings"] as? [[String: Any]])
    let defaultAgent = try XCTUnwrap(rows.first { $0["key"] as? String == "default-agent" })
    XCTAssertEqual(
      (defaultAgent["domain"] as? [String: Any])?["values"] as? [String], ["codex", "harness"],
      "config_list の default-agent 候補へ対象 WS のカスタム設定済みエージェントと harness が入る")
    let codexCmd = try XCTUnwrap(rows.first { $0["key"] as? String == "agent-command-codex" })
    XCTAssertEqual(
      (codexCmd["domain"] as? [String: Any])?["default"] as? String, "codex --no-daemon")
  }

  func testControlConfigListAndSetExposeHarnessAdapterCommands() throws {
    let wc = try launch()
    let expectedDefaults: [(String, String)] = [
      ("harness-adapter-command-claude", "claude-agent-acp"),
      ("harness-adapter-command-codex", "codex-acp"),
      ("harness-adapter-command-agy", "agy acp"),
    ]

    let setRes =
      try wc.session.controlConfigSet(
        key: "harness-adapter-command-codex", value: "  FOO=1 custom-codex-acp  ",
        scope: "workspace", workspaceId: wsBId
      ).get() as? [String: Any]
    XCTAssertEqual(setRes?["value"] as? String, "FOO=1 custom-codex-acp")

    if case .failure(let err) = wc.session.controlConfigSet(
      key: "harness-adapter-command-claude", value: "if true; then claude-agent-acp",
      scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "第 2 段構文違反は -32602")
    } else {
      XCTFail("POSIX 構文違反が config_set を通過した")
    }

    let configA = try XCTUnwrap(
      try wc.session.controlConfigList(workspaceId: wsAId).get() as? [String: Any])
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
      try wc.session.controlConfigList(workspaceId: wsBId).get() as? [String: Any])
    let rowsB = try XCTUnwrap(configB["settings"] as? [[String: Any]])
    let codexB = try XCTUnwrap(
      rowsB.first { $0["key"] as? String == "harness-adapter-command-codex" })
    XCTAssertEqual(codexB["value"] as? String, "FOO=1 custom-codex-acp")
  }

  func testControlResumeAgentReusesLiveTabAcrossWorkspacesWithOwningWorkspaceAgent() throws {
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandClaude] = "WSB=1 claude"
    let wc = try launch(wsBOverride: wsBOverride, terminals: TabTerminalsFake())

    let spawned = try wc.session.controlSpawnAgent(
      command: "claude", workspaceId: wsBId, cwd: nil, prompt: nil, openedByJob: false
    ).get()
    let liveTab = try XCTUnwrap(wc.session.controlResolveTab(spawned.tabId))
    wc.deliverReport(
      tab: liveTab, report: AgentHookReport(agent: "claude", state: "idle", sessionId: "s-live"))

    let reused = try wc.session.controlResumeAgent(
      command: "claude", sessionId: "s-live", workspaceId: nil, cwd: nil, openedByJob: false
    ).get()
    XCTAssertEqual(reused.tabId, spawned.tabId)
    XCTAssertEqual(reused.workspaceId, wsBId)
    XCTAssertEqual(reused.agent?.customCommand, "WSB=1 claude", "所属 WS B の launchCommand を返す")
    XCTAssertEqual(reused.readyAsOpened, true)
    liveTab.terminalBody?.applyCommandEnd()
    XCTAssertEqual(
      try wc.session.controlResumeAgent(
        command: "claude", sessionId: "s-live", workspaceId: nil, cwd: nil, openedByJob: false
      ).get().readyAsOpened, false, "シェルに戻ったエージェントには、続けて送れない")

    _ = try wc.session.controlConfigSet(
      key: "agent-command-claude", value: NSNull(), scope: "workspace", workspaceId: wsBId
    ).get()
    let reusedUnresolved = try wc.session.controlResumeAgent(
      command: "claude", sessionId: "s-live", workspaceId: nil, cwd: nil, openedByJob: false
    ).get()
    XCTAssertEqual(reusedUnresolved.tabId, spawned.tabId)
    let dict = reusedUnresolved.toDict(ready: true)
    let agentDict = try XCTUnwrap(dict["agent"] as? [String: Any])
    XCTAssertTrue(agentDict["path"] is NSNull)
    XCTAssertNil(agentDict["launchCommand"])
  }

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
    XCTAssertNil(
      wc.agentLauncher.resumeSpawn(
        for: AgentSession(command: "claude", sessionId: "s-dormant"), in: "/tmp",
        customCommand: nil),
      "カスタム起動コマンドが無く PATH でも見つからない CLI は再開できない（素のシェルで開く）")

    _ = try wc.session.controlConfigSet(
      key: "agent-command-claude", value: "WSB_LATE=1 my-claude",
      scope: "workspace", workspaceId: wsBId
    ).get()

    _ = wc.session.controlActivateWorkspace(workspaceId: wsBId)
    let command = try XCTUnwrap(dormant.terminalBody!.launch.command)
    XCTAssertTrue(command.hasPrefix("/bin/sh -c -- "), command)
    XCTAssertTrue(
      command.contains("WSB_LATE=1 my-claude \"$@\"") && command.contains("--resume s-dormant"),
      "起床時点の所属 WS B の最新設定で再開し、WS A の設定とは混線しない: \(command)")
  }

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
