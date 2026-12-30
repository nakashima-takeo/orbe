import AppKit
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerAgentLaunchCommandTests {

  func testShortcutsLaunchAndShowPaletteFollowingActiveWorkspaceCustomCommand() throws {
    var wsAOverride = SettingsLayer()
    wsAOverride[SettingKeys.agentCommandAgy] = "WSA=1 my-agy --dangerously-skip-permissions"
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB=1 my-codex --no-daemon"
    let wc = try launch(wsAOverride: wsAOverride, wsBOverride: wsBOverride)

    XCTAssertTrue(wc.handleWindowKeyCommand(.showAgentPalette))
    XCTAssertEqual(wc.model.overlay, .agentPalette)
    let paletteA = try XCTUnwrap(wc.model.agentPalette)
    let harnessLabel = wc.localization.string(.harnessAgentName)
    XCTAssertEqual(paletteA.render.rows.map(\.label), ["● agy", "  \(harnessLabel)"])

    let wsACountBefore = wc.workspaces[0].tabs.count
    paletteA.render.onActivate()
    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertEqual(wc.workspaces[0].tabs.count, wsACountBefore + 1)
    XCTAssertTrue(
      (wc.workspaces[0].tabs.last?.terminalBody?.launch.command ?? "").contains(
        "WSA=1 my-agy --dangerously-skip-permissions \"$@\""),
      "⌘⇧A の ↵ がアクティブ WS A のカスタム起動コマンドで新タブを開く")

    XCTAssertTrue(wc.handleWindowKeyCommand(.launchDefaultAgent))
    XCTAssertEqual(wc.workspaces[0].tabs.count, wsACountBefore + 2)
    XCTAssertTrue(
      (wc.workspaces[0].tabs.last?.terminalBody?.launch.command ?? "").contains(
        "WSA=1 my-agy --dangerously-skip-permissions \"$@\""),
      "⌘⇧C がアクティブ WS A のカスタム起動コマンドで新タブを開く")
    XCTAssertEqual(
      wc.workspaces[0].tabs.last?.terminalBody?.launch.env["PATH"], ShellPATH.shared.value(),
      "エージェントのタブは子プロセス用の PATH を受け取る")

    wc.session.switchWorkspace(to: 1)
    let wsBCountBefore = wc.workspaces[1].tabs.count
    XCTAssertTrue(wc.handleWindowKeyCommand(.launchDefaultAgent))
    XCTAssertEqual(wc.workspaces[1].tabs.count, wsBCountBefore + 1)
    XCTAssertTrue(
      (wc.workspaces[1].tabs.last?.terminalBody?.launch.command ?? "").contains(
        "WSB=1 my-codex --no-daemon \"$@\""),
      "workspace 切替後の ⌘⇧C が切替先 WS B のカスタム起動コマンドを使う")

    XCTAssertTrue(wc.handleWindowKeyCommand(.showAgentPalette))
    let paletteB = try XCTUnwrap(wc.model.agentPalette)
    XCTAssertEqual(paletteB.render.rows.map(\.label), ["● codex", "  \(harnessLabel)"])
  }

  func testControlSpawnDefaultAndResumeAgentCustomPathsAndGuards() throws {
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB=1 my-codex --no-daemon"
    let wc = try launch(wsBOverride: wsBOverride)

    if case .failure(let err) = wc.session.controlSpawnAgent(
      command: nil, workspaceId: wsAId, cwd: nil, prompt: nil, openedByJob: false)
    {
      XCTAssertEqual(err.code, -32000, "利用可能エージェントがゼロの WS は -32000")
    } else {
      XCTFail("利用可能ゼロの WS で command 省略 spawn_agent が成功した")
    }

    let spawned = try wc.session.controlSpawnAgent(
      command: nil, workspaceId: wsBId, cwd: nil, prompt: "最初の入力", openedByJob: false
    ).get()
    XCTAssertEqual(spawned.workspaceId, wsBId)
    XCTAssertEqual(spawned.agent?.command, "codex")
    XCTAssertEqual(spawned.agent?.customCommand, "WSB=1 my-codex --no-daemon")
    let spawnedTab = try XCTUnwrap(wc.session.controlResolveTab(spawned.tabId))
    let spawnCmd = try XCTUnwrap(spawnedTab.terminalBody!.launch.command)
    XCTAssertTrue(
      spawnCmd.contains("WSB=1 my-codex --no-daemon \"$@\"") && spawnCmd.contains("最初の入力"),
      "command 省略 spawn_agent が対象 WS B のカスタム起動コマンドと prompt を使う: \(spawnCmd)")

    wc.deliverReport(
      tab: spawnedTab, report: AgentHookReport(agent: "codex", state: "idle", sessionId: "s-guard"))
    if case .failure(let err) = wc.session.controlResumeAgent(
      command: "codex", sessionId: "s-guard", workspaceId: UUID(), cwd: nil, openedByJob: false)
    {
      XCTAssertEqual(err.code, -32004, "既存ライブタブがあっても未知 workspaceId は -32004")
    } else {
      XCTFail("未知 workspaceId が既存ライブタブ検出で素通りした")
    }

    if case .failure(let err) = wc.session.controlResumeAgent(
      command: "codex", sessionId: "s-fresh", workspaceId: wsAId, cwd: nil, openedByJob: false)
    {
      XCTAssertEqual(err.code, -32602, "未設定 WS への新規 resume_agent は -32602")
    } else {
      XCTFail("未設定 WS A で新規 resume_agent が成功した")
    }

    let resumed = try wc.session.controlResumeAgent(
      command: "codex", sessionId: "s-fresh", workspaceId: wsBId, cwd: nil, openedByJob: false
    ).get()
    XCTAssertEqual(resumed.workspaceId, wsBId)
    XCTAssertEqual(resumed.agent?.customCommand, "WSB=1 my-codex --no-daemon")
    let resumedTab = try XCTUnwrap(wc.session.controlResolveTab(resumed.tabId))
    let resumeCmd = try XCTUnwrap(resumedTab.terminalBody!.launch.command)
    XCTAssertTrue(
      resumeCmd.contains("WSB=1 my-codex --no-daemon \"$@\"")
        && resumeCmd.contains("resume s-fresh"),
      "ライブタブ不在時は対象 WS B のカスタム起動コマンドで新規再開する: \(resumeCmd)")
  }

  func testHarnessFallbackControlDomainAndSpawnAgentIsolationFromHarness() throws {
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB=1 my-codex --no-daemon"
    wsBOverride[SettingKeys.defaultAgent] = AgentLaunchOption.harnessCommand
    let wc = try launch(wsBOverride: wsBOverride)
    wsBOverride[SettingKeys.harnessFallbackThreshold] = .percent85
    wsBOverride[SettingKeys.harnessFallbackOverage] = .afterPlan
    wc.workspaces[1].settingsOverride = wsBOverride

    let list = try XCTUnwrap(
      try wc.session.controlConfigList(workspaceId: wsBId).get() as? [String: Any])
    let entries = try XCTUnwrap(list["settings"] as? [[String: Any]])
    let threshold = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-fallback-threshold" })
    XCTAssertEqual(threshold["type"] as? String, "int")
    XCTAssertEqual(threshold["scope"] as? String, "default", "workspace の値は由来にならない")
    XCTAssertEqual(threshold["value"] as? Int, 100)
    let thresholdDomain = try XCTUnwrap(threshold["domain"] as? [String: Any])
    XCTAssertEqual(thresholdDomain["values"] as? [Int], [100, 95, 90, 85])
    XCTAssertEqual(thresholdDomain["unit"] as? String, "%")
    let overage = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-fallback-overage" })
    XCTAssertEqual(overage["scope"] as? String, "default")
    XCTAssertEqual(overage["value"] as? String, "never")
    XCTAssertEqual(
      (overage["domain"] as? [String: Any])?["values"] as? [String], ["never", "after-plan"])
    let defaultEntry = try XCTUnwrap(entries.first { $0["key"] as? String == "default-agent" })
    XCTAssertEqual(
      (defaultEntry["domain"] as? [String: Any])?["values"] as? [String],
      ["codex", "harness"])

    for key in ["harness-fallback-threshold", "harness-fallback-overage"] {
      guard
        case .failure(let refused) = wc.session.controlConfigSet(
          key: key, value: NSNull(), scope: "workspace", workspaceId: wsBId)
      else { return XCTFail("アプリ全体の設定 \(key) を workspace へ書けた") }
      XCTAssertEqual(refused.code, -32602)
      XCTAssertEqual(
        refused.message,
        "invalid scope: \(key) is global-only and cannot be overridden per workspace")
    }
    XCTAssertNoThrow(
      try wc.session.controlConfigSet(
        key: "harness-fallback-threshold", value: 90, scope: "global", workspaceId: nil
      ).get())
    if case .failure(let err) = wc.session.controlConfigSet(
      key: "harness-fallback-threshold", value: 87, scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "選択肢外のしきい値は拒否する")
    } else {
      XCTFail("harness-fallback-threshold への 87 設定が通った")
    }

    let spawned = try wc.session.controlSpawnAgent(
      command: nil, workspaceId: wsBId, cwd: nil, prompt: nil, openedByJob: false
    ).get()
    XCTAssertEqual(spawned.agent?.command, "codex")

    if case .failure(let err) = wc.session.controlSpawnAgent(
      command: "harness", workspaceId: wsBId, cwd: nil, prompt: nil, openedByJob: false)
    {
      XCTAssertEqual(err.code, -32602, "spawn_agent の明示 harness 指定は拒否する")
    } else {
      XCTFail("spawn_agent の明示 harness 指定が通った")
    }
  }
}
