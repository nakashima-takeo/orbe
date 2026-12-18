import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` における `config_list`/`config_set` の `harness-approval-policy` 契約と、
/// 新規ハーネスタブ起動時（`prepareHarnessConnectPlan` → `HarnessHubRegistry.openNew`）の
/// workspace 実効設定反映・既存稼働会話への非遡及・次会話への反映を守る。
extension WindowControllerHarnessSettingsTests {
  /// 制御 API での値域公開と設定・拒否、新規ハーネス起動時の WS 実効承認ポリシー適用、
  /// および起動後の設定変更が既存会話へ遡及せず以降の新規会話にのみ効くことを実プロセス経由で検証する。
  func testApprovalPolicyControlApiLaunchWiringAndNoRetroactiveChange() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    let repo = try TempGitRepo(name: "wc-approval-launch")
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    global[SettingKeys.harnessAdapterCommandClaude] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
    global[SettingKeys.harnessApprovalPolicy] = .ask
    SettingsPersistence.saveGlobal(global)

    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.harnessApprovalPolicy] = .never
    let wsId = UUID()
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

    let wc = WindowController(window: OrbeWindowFake())
    defer {
      HarnessEngineTestSupport.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    try verifyApprovalPolicyControlApi(wc: wc, wsId: wsId)
    let firstHub = try launchAndAwaitLiveHub(wc: wc, cwd: repo.root)
    XCTAssertEqual(firstHub.approvalPolicy, .never, "WS 上書き値 .never が新規会話へ適用される")
    XCTAssertEqual(try querySessionMode(in: firstHub), "bypassPermissions")

    // WS 上書きを解除すると global 値 .ask へ戻るが、既存の稼働中会話には遡及しない。
    XCTAssertNoThrow(
      try wc.controlConfigSet(
        key: "harness-approval-policy", value: NSNull(), scope: "workspace", workspaceId: wsId
      ).get())
    XCTAssertEqual(firstHub.approvalPolicy, .never, "設定変更は既存稼働会話へ遡及適用しない")

    // 以降の新規会話には解除後の実効値（global の .ask）が適用される。
    let secondHub = try launchAndAwaitLiveHub(wc: wc, cwd: repo.root)
    XCTAssertEqual(secondHub.approvalPolicy, .ask, "WS 上書き解除後の新規会話は global の .ask を継承する")
    XCTAssertEqual(try querySessionMode(in: secondHub), "default")
  }

  private func verifyApprovalPolicyControlApi(wc: WindowController, wsId: UUID) throws {
    let list = try XCTUnwrap(
      try wc.controlConfigList(workspaceId: wsId).get() as? [String: Any])
    let entries = try XCTUnwrap(list["settings"] as? [[String: Any]])
    let entry = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-approval-policy" })
    XCTAssertEqual(entry["type"] as? String, "enum")
    XCTAssertEqual(entry["value"] as? String, "never")
    XCTAssertEqual(entry["scope"] as? String, "workspace")
    XCTAssertEqual(
      (entry["domain"] as? [String: Any])?["values"] as? [String],
      ["ask", "auto", "never"])

    if case .failure(let err) = wc.controlConfigSet(
      key: "harness-approval-policy", value: "none", scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "許容外値は -32602 で拒否する")
    } else {
      XCTFail("harness-approval-policy に許容外値 none が通った")
    }
  }

  /// 新規ハーネスタブは最初の送信で接続するため、初回入力付きで開き、その 1 ターンの完了まで待つ。
  private func launchAndAwaitLiveHub(wc: WindowController, cwd: String) throws -> HarnessHub {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: cwd, firstInput: "!say ready", selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    pumpMain(
      until: {
        guard let hub = body.hostView.streamModel?.liveHub else { return false }
        return HarnessEngineTestSupport.outcomeCount(in: hub) >= 1
      },
      timeout: HarnessEngineTestSupport.timeout,
      "新規ハーネスタブのライブ接続と初回ターンの完了")
    return try XCTUnwrap(body.hostView.streamModel?.liveHub)
  }

  private func querySessionMode(in hub: HarnessHub) throws -> String {
    let before = HarnessEngineTestSupport.outcomeCount(in: hub)
    let earlier = HarnessEngineTestSupport.messages(in: hub, sessionId: "s1")
    hub.submitHuman("!session-info")
    HarnessEngineTestSupport.waitForOutcomes(in: hub, atLeast: before + 1)
    let raw = String(
      HarnessEngineTestSupport.messages(in: hub, sessionId: "s1").dropFirst(earlier.count))
    let obj = try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8))?.objectValue)
    return try XCTUnwrap(obj["mode"]?.stringValue)
  }
}
