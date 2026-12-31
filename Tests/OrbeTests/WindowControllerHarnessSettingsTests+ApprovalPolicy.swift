import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessSettingsTests {
  func testApprovalPolicyControlApiLaunchWiringAndNoRetroactiveChange() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    let repo = try TempGitRepo(name: "wc-approval-launch")
    var global = SettingsLayer()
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
      wc.session.finalizeHarnessForTermination()
    }

    try verifyApprovalPolicyControlApi(wc: wc, wsId: wsId)
    let firstHub = try launchAndAwaitLiveHub(wc: wc, cwd: repo.root)
    XCTAssertEqual(firstHub.approvalPolicy, .never, "WS 上書き値 .never が新規会話へ適用される")
    XCTAssertEqual(try querySessionMode(in: firstHub), "bypassPermissions")

    XCTAssertNoThrow(
      try wc.session.controlConfigSet(
        key: "harness-approval-policy", value: NSNull(), scope: "workspace", workspaceId: wsId
      ).get())
    XCTAssertEqual(firstHub.approvalPolicy, .never, "設定変更は既存稼働会話へ遡及適用しない")

    let secondHub = try launchAndAwaitLiveHub(wc: wc, cwd: repo.root)
    XCTAssertEqual(secondHub.approvalPolicy, .ask, "WS 上書き解除後の新規会話は global の .ask を継承する")
    XCTAssertEqual(try querySessionMode(in: secondHub), "default")
  }

  private func verifyApprovalPolicyControlApi(wc: WindowController, wsId: UUID) throws {
    let list = try XCTUnwrap(
      try wc.session.controlConfigList(workspaceId: wsId).get() as? [String: Any])
    let entries = try XCTUnwrap(list["settings"] as? [[String: Any]])
    let entry = try XCTUnwrap(
      entries.first { $0["key"] as? String == "harness-approval-policy" })
    XCTAssertEqual(entry["type"] as? String, "enum")
    XCTAssertEqual(entry["value"] as? String, "never")
    XCTAssertEqual(entry["scope"] as? String, "workspace")
    XCTAssertEqual(
      (entry["domain"] as? [String: Any])?["values"] as? [String],
      ["ask", "auto", "never"])

    if case .failure(let err) = wc.session.controlConfigSet(
      key: "harness-approval-policy", value: "none", scope: "global", workspaceId: nil)
    {
      XCTAssertEqual(err.code, -32602, "許容外値は -32602 で拒否する")
    } else {
      XCTFail("harness-approval-policy に許容外値 none が通った")
    }
  }

  private func launchAndAwaitLiveHub(wc: WindowController, cwd: String) throws -> HarnessHub {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: cwd, firstInput: "!say ready", selection: .tab))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    pumpMain(
      until: {
        guard let hub = wc.harnessHost(of: body)?.streamModel?.liveHub else { return false }
        return HarnessEngineTestSupport.outcomeCount(in: hub) >= 1
      },
      timeout: HarnessEngineTestSupport.timeout,
      "新規ハーネスタブのライブ接続と初回ターンの完了")
    return try XCTUnwrap(wc.harnessHost(of: body)?.streamModel?.liveHub)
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
