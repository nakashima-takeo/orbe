import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の ⌘⇧C / ⌘⇧A 配線（WS 切替追従）と、`controlSpawnAgent`（command 省略）・
/// `controlResumeAgent`（未知 WS ガード・ライブタブ不在時の新規カスタム再開）の結合検証。
extension WindowControllerAgentLaunchCommandTests {

  /// ⌘⇧C・⌘⇧A は `effectiveSettings` / `reloadPalette` / `onLaunch` を通じてアクティブ WS の
  /// カスタム起動コマンドに追従し、workspace 切替後も切替先 WS のカスタム設定だけを使う。
  func testShortcutsLaunchAndShowPaletteFollowingActiveWorkspaceCustomCommand() throws {
    var wsAOverride = SettingsLayer()
    wsAOverride[SettingKeys.agentCommandAgy] = "WSA=1 my-agy --dangerously-skip-permissions"
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB=1 my-codex --no-daemon"
    let wc = try launch(wsAOverride: wsAOverride, wsBOverride: wsBOverride)

    // WS A で ⌘⇧A: 利用可能一覧へ WS A のカスタム agy が載り、↵ でそのまま起動する。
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
      (wc.workspaces[0].tabs.last?.surface?.initialCommand ?? "").contains(
        "WSA=1 my-agy --dangerously-skip-permissions \"$@\""),
      "⌘⇧A の ↵ がアクティブ WS A のカスタム起動コマンドで新タブを開く")

    // WS A で ⌘⇧C: デフォルト解決された WS A のカスタム agy を直接起動する。
    XCTAssertTrue(wc.handleWindowKeyCommand(.launchDefaultAgent))
    XCTAssertEqual(wc.workspaces[0].tabs.count, wsACountBefore + 2)
    XCTAssertTrue(
      (wc.workspaces[0].tabs.last?.surface?.initialCommand ?? "").contains(
        "WSA=1 my-agy --dangerously-skip-permissions \"$@\""),
      "⌘⇧C がアクティブ WS A のカスタム起動コマンドで新タブを開く")

    // WS B へ切替: ⌘⇧C と ⌘⇧A の両方が WS B のカスタム codex へ追従し、WS A と混線しない。
    wc.switchWorkspace(to: 1)
    let wsBCountBefore = wc.workspaces[1].tabs.count
    XCTAssertTrue(wc.handleWindowKeyCommand(.launchDefaultAgent))
    XCTAssertEqual(wc.workspaces[1].tabs.count, wsBCountBefore + 1)
    XCTAssertTrue(
      (wc.workspaces[1].tabs.last?.surface?.initialCommand ?? "").contains(
        "WSB=1 my-codex --no-daemon \"$@\""),
      "workspace 切替後の ⌘⇧C が切替先 WS B のカスタム起動コマンドを使う")

    XCTAssertTrue(wc.handleWindowKeyCommand(.showAgentPalette))
    let paletteB = try XCTUnwrap(wc.model.agentPalette)
    XCTAssertEqual(paletteB.render.rows.map(\.label), ["● codex", "  \(harnessLabel)"])
  }

  /// `controlSpawnAgent` の `command` 省略経路（カスタム解決・利用可能ゼロの `-32000`）と、
  /// `controlResumeAgent` の既存ライブタブあり未知 WS `-32004` ガード・
  /// ライブタブ不在時の新規カスタム再開 / 未設定 `-32602` 拒否を検証する。
  func testControlSpawnDefaultAndResumeAgentCustomPathsAndGuards() throws {
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB=1 my-codex --no-daemon"
    let wc = try launch(wsBOverride: wsBOverride)

    if case .failure(let err) = wc.controlSpawnAgent(
      command: nil, workspaceId: wsAId, cwd: nil, prompt: nil)
    {
      XCTAssertEqual(err.code, -32000, "利用可能エージェントがゼロの WS は -32000")
    } else {
      XCTFail("利用可能ゼロの WS で command 省略 spawn_agent が成功した")
    }

    let spawned = try wc.controlSpawnAgent(
      command: nil, workspaceId: wsBId, cwd: nil, prompt: "最初の入力"
    ).get()
    XCTAssertEqual(spawned.workspaceId, wsBId)
    XCTAssertEqual(spawned.agent?.command, "codex")
    XCTAssertEqual(spawned.agent?.customCommand, "WSB=1 my-codex --no-daemon")
    let spawnedTab = try XCTUnwrap(wc.controlResolveTab(spawned.tabId))
    let spawnCmd = try XCTUnwrap(spawnedTab.surface!.initialCommand)
    XCTAssertTrue(
      spawnCmd.contains("WSB=1 my-codex --no-daemon \"$@\"") && spawnCmd.contains("最初の入力"),
      "command 省略 spawn_agent が対象 WS B のカスタム起動コマンドと prompt を使う: \(spawnCmd)")

    // 既存ライブタブが存在していても、未知 workspaceId は再利用より先に -32004 で拒否する。
    wc.controlReportAgent(
      tab: spawnedTab, report: AgentHookReport(agent: "codex", state: "idle", sessionId: "s-guard"))
    if case .failure(let err) = wc.controlResumeAgent(
      command: "codex", sessionId: "s-guard", workspaceId: UUID(), cwd: nil)
    {
      XCTAssertEqual(err.code, -32004, "既存ライブタブがあっても未知 workspaceId は -32004")
    } else {
      XCTFail("未知 workspaceId が既存ライブタブ検出で素通りした")
    }

    // ライブタブ不在時: 未設定 WS A は -32602、カスタム設定あり WS B は新規カスタム再開する。
    if case .failure(let err) = wc.controlResumeAgent(
      command: "codex", sessionId: "s-fresh", workspaceId: wsAId, cwd: nil)
    {
      XCTAssertEqual(err.code, -32602, "未設定 WS への新規 resume_agent は -32602")
    } else {
      XCTFail("未設定 WS A で新規 resume_agent が成功した")
    }

    let resumed = try wc.controlResumeAgent(
      command: "codex", sessionId: "s-fresh", workspaceId: wsBId, cwd: nil
    ).get()
    XCTAssertEqual(resumed.workspaceId, wsBId)
    XCTAssertEqual(resumed.agent?.customCommand, "WSB=1 my-codex --no-daemon")
    let resumedTab = try XCTUnwrap(wc.controlResolveTab(resumed.tabId))
    let resumeCmd = try XCTUnwrap(resumedTab.surface!.initialCommand)
    XCTAssertTrue(
      resumeCmd.contains("WSB=1 my-codex --no-daemon \"$@\"")
        && resumeCmd.contains("resume s-fresh"),
      "ライブタブ不在時は対象 WS B のカスタム起動コマンドで新規再開する: \(resumeCmd)")
  }

  /// `config_list`/`config_set` のハーネス切替条件 2 項目の値域整合と、`default-agent = "harness"` 設定時に
  /// `spawn_agent` が外部 CLI 先頭へフォールバックし明示 `"harness"` を `-32602` 拒否する境界を守る。
  func testHarnessFallbackControlDomainAndSpawnAgentIsolationFromHarness() throws {
    var wsBOverride = SettingsLayer()
    wsBOverride[SettingKeys.agentCommandCodex] = "WSB=1 my-codex --no-daemon"
    wsBOverride[SettingKeys.defaultAgent] = AgentLaunchOption.harnessCommand
    let wc = try launch(wsBOverride: wsBOverride)

    let list = try XCTUnwrap(
      try wc.controlConfigList(workspaceId: wsBId).get() as? [String: Any])
    let entries = try XCTUnwrap(list["settings"] as? [[String: Any]])
    let threshold = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-fallback-threshold" })
    XCTAssertEqual(threshold["type"] as? String, "int")
    let thresholdDomain = try XCTUnwrap(threshold["domain"] as? [String: Any])
    XCTAssertEqual(thresholdDomain["values"] as? [Int], [100, 95, 90, 85])
    XCTAssertEqual(thresholdDomain["unit"] as? String, "%")
    let overage = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-fallback-overage" })
    XCTAssertEqual(
      (overage["domain"] as? [String: Any])?["values"] as? [String], ["never", "after-plan"])
    let defaultEntry = try XCTUnwrap(entries.first { $0["key"] as? String == "default-agent" })
    XCTAssertEqual(
      (defaultEntry["domain"] as? [String: Any])?["values"] as? [String],
      ["codex", "harness"])

    XCTAssertNoThrow(
      try wc.controlConfigSet(
        key: "harness-fallback-threshold", value: 90, scope: "workspace", workspaceId: wsBId
      ).get())
    if case .failure(let err) = wc.controlConfigSet(
      key: "harness-fallback-threshold", value: 87, scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "選択肢外のしきい値は拒否する")
    } else {
      XCTFail("harness-fallback-threshold への 87 設定が通った")
    }

    // default-agent = "harness" でも spawn_agent 省略時は外部 CLI 先頭へフォールバック。
    let spawned = try wc.controlSpawnAgent(
      command: nil, workspaceId: wsBId, cwd: nil, prompt: nil
    ).get()
    XCTAssertEqual(spawned.agent?.command, "codex")

    // 明示 "harness" は -32602 拒否。
    if case .failure(let err) = wc.controlSpawnAgent(
      command: "harness", workspaceId: wsBId, cwd: nil, prompt: nil)
    {
      XCTAssertEqual(err.code, -32602, "spawn_agent の明示 harness 指定は拒否する")
    } else {
      XCTFail("spawn_agent の明示 harness 指定が通った")
    }
  }
}
