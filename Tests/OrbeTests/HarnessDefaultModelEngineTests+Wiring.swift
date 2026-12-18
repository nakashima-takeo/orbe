import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` における制御 API（`config_list`/`config_set`）・実 `orb config` プロセス往復・
/// 新規起動および再開起動（過去子保存モデル維持＋新規子への最新 WS 既定モデル適用）への配線を守る。
extension HarnessDefaultModelEngineTests {
  /// `WindowController` の `config_list`/`config_set`（`null` 解除・`-32602` 拒否含む）と、
  /// 新規起動・再開起動（親・過去子の保存モデル維持＋再開後新規子への最新 WS `defaultModels` 適用）を
  /// 実プロセス経由で検証する。
  func testWindowControllerControlApiFreshAndResumeDefaultModelWiring() throws {
    try Support.stageBundledOrbeMcp()
    let repo = try TempGitRepo(name: "wc-default-model-launch")
    let wsId = UUID()
    let wc = try makeDefaultModelLaunchWindowController(repo: repo, wsId: wsId)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    try seedUserCodexWorkerRole(in: wc)
    try verifyDefaultModelControlApi(wc: wc, wsId: wsId)

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "hello", selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    pumpMain(
      until: { body.hostView.streamModel?.liveHub != nil },
      timeout: Support.timeout, "新規ハーネスタブの接続完了")
    let liveHub = try XCTUnwrap(body.hostView.streamModel?.liveHub)
    XCTAssertEqual(liveHub.sessionSnapshot(id: "s1")?.model, "fake-large")
    Support.waitForOutcomes(in: liveHub, sessionId: "s1", atLeast: 1)

    // 新規会話内でモデル未指定の役割子 s2 を起動すると当時の WS/global 実効既定（codex = fake-large）が効く。
    liveHub.submitHuman(
      try Support.toolLine("Agent", ["role": "codex-worker", "prompt": "!say before-resume"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: liveHub, sessionId: "s1") >= 3
          && liveHub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "新規会話での子 s2 完了と自動休止")
    XCTAssertEqual(liveHub.sessionSnapshot(id: "s2")?.model, "fake-large")

    let resumedHub = try shutdownUpdateAndResume(
      wc: wc, liveHub: liveHub, body: body, tab: tab, wsId: wsId)
    XCTAssertEqual(resumedHub.sessionSnapshot(id: "s1")?.model, "fake-large", "再開親は保存モデル維持")

    // 再開会話で過去子 s2 を継続すると保存モデル fake-large を維持し、新規子 s3 には最新 WS 既定 fake-small が効く。
    let resumeCount = Support.outcomeCount(in: resumedHub, sessionId: "s1")
    resumedHub.submitHuman(
      try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say resumed-child"]))
    Support.waitForOutcomes(in: resumedHub, sessionId: "s1", atLeast: resumeCount + 2)
    XCTAssertEqual(resumedHub.sessionSnapshot(id: "s2")?.model, "fake-large", "再開過去子は保存モデル維持")

    let newChildCount = Support.outcomeCount(in: resumedHub, sessionId: "s1")
    resumedHub.submitHuman(
      try Support.toolLine("Agent", ["role": "codex-worker", "prompt": "!say fresh-after-resume"]))
    Support.waitForOutcomes(in: resumedHub, sessionId: "s1", atLeast: newChildCount + 2)
    XCTAssertEqual(
      resumedHub.sessionSnapshot(id: "s3")?.model, "fake-small",
      "再開後に新規起動する役割子へ最新 WS 実効 defaultModels が適用される")
  }

  /// 実 `orb` CLI プロセス越しに `harness-default-model-*` の `set`/`get`/`unset`（global・`--workspace`）
  /// と空文字拒否（exit 1 / RPC `-32602`）が往復することを検証する。
  func testOrbCliConfigSetGetUnsetRoundTripForDefaultModels() throws {
    let repo = try TempGitRepo(name: "orb-cli-default-model")
    let wsId = UUID()
    let wc = try makeDefaultModelLaunchWindowController(repo: repo, wsId: wsId)
    let control = ControlProcess(target: wc)
    defer {
      control.teardown()
      wc.finalizeHarnessForTermination()
    }

    let key = "harness-default-model-agy"
    XCTAssertTrue(control.orbJSON(["config", "get", key])["value"] is NSNull)
    XCTAssertEqual(control.orbJSON(["config", "get", key])["scope"] as? String, "default")

    XCTAssertEqual(control.orb(["config", "set", key, "agy-global"]).status, 0)
    let globalRow = control.orbJSON(["config", "get", key])
    XCTAssertEqual(globalRow["value"] as? String, "agy-global")
    XCTAssertEqual(globalRow["scope"] as? String, "global")

    XCTAssertEqual(control.orb(["config", "set", key, "agy-ws", "--workspace"]).status, 0)
    let wsRow = control.orbJSON(["config", "get", key])
    XCTAssertEqual(wsRow["value"] as? String, "agy-ws")
    XCTAssertEqual(wsRow["scope"] as? String, "workspace")

    XCTAssertEqual(control.orb(["config", "unset", key, "--workspace"]).status, 0)
    XCTAssertEqual(control.orbJSON(["config", "get", key])["value"] as? String, "agy-global")
    XCTAssertEqual(control.orbJSON(["config", "get", key])["scope"] as? String, "global")

    XCTAssertEqual(control.orb(["config", "unset", key]).status, 0)
    XCTAssertTrue(control.orbJSON(["config", "get", key])["value"] is NSNull)

    let emptyRejected = control.orb(["config", "set", key, ""])
    XCTAssertEqual(emptyRejected.status, 1, "空文字は control の -32602 で exit 1 拒否する")
    XCTAssertTrue(emptyRejected.stderr.contains("-32602"), emptyRejected.stderr)
  }

  private func makeDefaultModelLaunchWindowController(
    repo: TempGitRepo, wsId: UUID
  ) throws -> WindowController {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    global[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    global[SettingKeys.harnessDefaultModelClaude] = "fake-small"
    global[SettingKeys.harnessDefaultModelCodex] = "fake-large"
    SettingsPersistence.saveGlobal(global)

    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.harnessDefaultModelClaude] = "fake-large"
    try JSONEncoder().encode(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: 0,
        workspaces: [
          WorkspaceState(
            name: "main", rootPath: repo.root, activeTab: 0,
            tabs: [.terminal(cwd: repo.root)], settingsOverride: wsOverride, id: wsId)
        ])
    ).write(to: workspacesFile())
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    return WindowController(window: OrbeWindowFake())
  }

  private func seedUserCodexWorkerRole(in wc: WindowController) throws {
    let rolesDir = HomeFolder.url.appendingPathComponent("roles", isDirectory: true)
    try FileManager.default.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try Data("---\ndescription: codex worker\n---\nbody\n".utf8)
      .write(to: rolesDir.appendingPathComponent("codex-worker.md"))
    try wc.harnessRuntime.configStore.setRoleAssignment(
      HarnessRoleAssignment(kind: .codex, model: nil), for: "codex-worker", scope: .global)
  }

  private func shutdownUpdateAndResume(
    wc: WindowController,
    liveHub: HarnessHub,
    body: HarnessTabBody,
    tab: WorkspaceTab,
    wsId: UUID
  ) throws -> HarnessHub {
    let conversationId = liveHub.conversationId
    _ = wc.harnessHubRegistry.beginShutdown(hub: liveHub)
    pumpMain(
      until: { !wc.hasAnyLiveHarnessEntries },
      timeout: Support.timeout, "既存ハブの停止完了")
    _ = try wc.controlConfigSet(
      key: "harness-default-model-codex", value: "fake-small", scope: "workspace", workspaceId: wsId
    ).get()
    let saved = try wc.harnessRuntime.conversationStore.loadConversation(id: conversationId)
    wc.startHarnessResumeIfNeeded(
      saved: saved, body: body, tab: tab, workspace: wc.workspaces[0])
    pumpMain(
      until: {
        guard let resumed = body.hostView.streamModel?.liveHub else { return false }
        return resumed !== liveHub
      },
      timeout: Support.timeout, "再開ハーネスタブの接続完了")
    return try XCTUnwrap(body.hostView.streamModel?.liveHub)
  }

  private func verifyDefaultModelControlApi(wc: WindowController, wsId: UUID) throws {
    let list = try XCTUnwrap(try wc.controlConfigList(workspaceId: wsId).get() as? [String: Any])
    let entries = try XCTUnwrap(list["settings"] as? [[String: Any]])
    let claude = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-default-model-claude" })
    XCTAssertEqual(claude["type"] as? String, "string")
    XCTAssertEqual(claude["value"] as? String, "fake-large")
    XCTAssertEqual(claude["scope"] as? String, "workspace")
    XCTAssertEqual((claude["domain"] as? [String: Any])?["maxScalars"] as? Int, 256)

    let agy = try XCTUnwrap(entries.first { $0["key"] as? String == "harness-default-model-agy" })
    XCTAssertTrue(agy["value"] is NSNull, "未設定 CLI は null を返す")
    XCTAssertEqual(agy["scope"] as? String, "default")

    // null 解除で workspace 上書きが外れ global 値へ戻り、再設定で workspace へ戻る。
    _ = try wc.controlConfigSet(
      key: "harness-default-model-claude", value: NSNull(), scope: "workspace", workspaceId: wsId
    ).get()
    let afterClear = try XCTUnwrap(
      (try wc.controlConfigList(workspaceId: wsId).get() as? [String: Any])?["settings"]
        as? [[String: Any]])
    let claudeAfterClear = try XCTUnwrap(
      afterClear.first { $0["key"] as? String == "harness-default-model-claude" })
    XCTAssertEqual(claudeAfterClear["value"] as? String, "fake-small")
    XCTAssertEqual(claudeAfterClear["scope"] as? String, "global")
    _ = try wc.controlConfigSet(
      key: "harness-default-model-claude", value: "fake-large", scope: "workspace",
      workspaceId: wsId
    ).get()

    if case .failure(let err) = wc.controlConfigSet(
      key: "harness-default-model-claude", value: "", scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "空文字は -32602 で拒否する")
    } else {
      XCTFail("空文字が受理された")
    }
  }
}
