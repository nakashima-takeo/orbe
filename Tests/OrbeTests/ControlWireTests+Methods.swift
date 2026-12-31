import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {

  func testDomainFailureReachesWireUnchanged() {
    let fake = FakeControlTarget()
    fake.domainFailure = ControlError(code: -31999, message: "domain refused")
    let wire = startWire(target: fake)
    var id = 0

    let resultReturning = [
      "list_tabs", "list_agents", "read_conversation", "get_request", "spawn", "focus_tab",
      "close_tab",
      "open_file", "open_diff",
      "spawn_agent", "resume_agent", "prompt_agent",
      "config_list", "config_set", "create_workspace", "rename_workspace",
      "set_workspace_root", "remove_workspace", "restore_sessions",
      "harness_status", "harness_plugin_list", "harness_plugin_set", "harness_agent_list",
      "harness_plugin_register", "harness_plugin_update", "harness_plugin_auto_update_set",
      "harness_plugin_unregister",
      "harness_priority_list", "harness_priority_set", "harness_priority_note_set",
      "harness_trust_list", "harness_trust_revoke",
    ]
    let fixtures = fixtures(fake)

    for method in resultReturning {
      guard let params = fixtures[method] else {
        XCTFail("\(method) の正しい params 一式が表に無い")
        continue
      }
      id += 1
      let response = wire.request(id: id, method: method, params: params)

      XCTAssertEqual(
        errorCode(response), -31999,
        "\(method) は target が返した code をそのまま出す（自前のコードへ書き換えない）")
      XCTAssertEqual(
        (response?["error"] as? [String: Any])?["message"] as? String, "domain refused",
        "\(method) は message も素通しする（クライアントが理由を読む唯一の手掛かり）")
      XCTAssertNil(response?["result"], "\(method) の失敗に result を同居させない")
    }
  }

  func testListMethodsWrapResultsUnderTheirOwnKey() {
    let fake = FakeControlTarget()
    fake.workspaces = [["id": 1]]
    fake.tabs = [["tabId": 1], ["tabId": 2]]
    fake.agents = [["command": "a"], ["command": "b"], ["command": "c"]]
    let wire = startWire(target: fake)

    func wrapped(_ id: Int, _ method: String, _ key: String) -> Int? {
      let result = wire.request(id: id, method: method)?["result"] as? [String: Any]
      return (result?[key] as? [[String: Any]])?.count
    }

    XCTAssertEqual(
      wrapped(1, "list_workspaces", "workspaces"), 1, "list_workspaces は workspaces で包む")
    XCTAssertEqual(wrapped(2, "list_tabs", "tabs"), 2, "list_tabs は tabs で包む")
    XCTAssertEqual(wrapped(3, "list_agents", "agents"), 3, "list_agents は agents で包む")
  }

  func testTabTargetedSuccessPayloadKeysAreFixed() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let tab = fake.tabId
    func result(_ id: Int, _ method: String, _ params: [String: Any]) -> [String: Any]? {
      wire.request(id: id, method: method, params: params)?["result"] as? [String: Any]
    }

    XCTAssertEqual(
      result(1, "get_tab_text", ["tabId": tab])?["text"] as? String, TabTerminalFake.visibleText,
      "get_tab_text は text で返す")
    XCTAssertEqual(
      result(2, "send_text", ["tabId": tab, "text": "hi"])?["ok"] as? Bool, true,
      "send_text の成功は ok: true")
    XCTAssertEqual(
      result(3, "send_key", ["tabId": tab, "key": "enter"])?["ok"] as? Bool, true,
      "send_key の成功は ok: true")
  }

  func testActivateWorkspaceReturnsActiveIdAndTabIds() {
    let fake = FakeControlTarget()
    let workspace = UUID()
    fake.activateResult = (activeWorkspaceId: workspace, tabIds: [11, 12])
    let wire = startWire(target: fake)

    let result =
      wire.request(
        id: 1, method: "activate_workspace", params: ["workspaceId": workspace.uuidString])?[
        "result"] as? [String: Any]

    XCTAssertEqual(
      result?["activeWorkspaceId"] as? String, workspace.uuidString,
      "前面化した workspace を activeWorkspaceId で返す")
    XCTAssertEqual(result?["tabIds"] as? [Int], [11, 12], "workspace の全タブを tabIds で返す")
  }

  func testQuitForUpdateAnswersWhetherTheQuitIsAccepted() {
    let wire = startWire(target: FakeControlTarget())

    for accepts in [true, false] {
      ControlServer.shared.onQuitForUpdate = { $0(accepts) }

      let result = wire.request(id: 1, method: "quit_for_update")?["result"] as? [String: Any]

      XCTAssertEqual(result?["accepted"] as? Bool, accepts)
    }
  }

  func testDestinationIdsReachTheirOwnDomainVerb() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let (renamed, rooted, removed, activated) = (UUID(), UUID(), UUID(), UUID())

    _ = wire.request(id: 2, method: "focus_tab", params: ["tabId": 82])
    _ = wire.request(id: 3, method: "close_tab", params: ["tabId": 83])
    _ = wire.request(id: 9, method: "open_file", params: ["tabId": 89, "path": "a.swift"])
    _ = wire.request(
      id: 10, method: "open_diff", params: ["tabId": 90, "path": "b.swift", "kind": "staged"])
    _ = wire.request(
      id: 4, method: "rename_workspace", params: ["workspaceId": renamed.uuidString, "name": "r"])
    _ = wire.request(
      id: 5, method: "set_workspace_root",
      params: ["workspaceId": rooted.uuidString, "rootPath": "/tmp/r"])
    _ = wire.request(
      id: 6, method: "remove_workspace", params: ["workspaceId": removed.uuidString])
    _ = wire.request(
      id: 7, method: "activate_workspace", params: ["workspaceId": activated.uuidString])
    _ = wire.request(
      id: 8, method: "prompt_agent", params: ["tabId": fake.tabId, "text": "p", "timeoutMs": 10])

    XCTAssertEqual(fake.focusedTabIds, [82], "focus_tab は controlFocusTab へ tabId を渡す")
    XCTAssertEqual(fake.closedTabIds, [83], "close_tab は controlCloseTab へ tabId を渡す")
    XCTAssertEqual(fake.openedFiles.last?.tabId, 89, "open_file は controlOpenFile へ tabId を渡す")
    XCTAssertEqual(fake.openedFiles.last?.path, "a.swift", "open_file は path をそのまま渡す")
    XCTAssertEqual(fake.openedDiffs.last?.tabId, 90, "open_diff は controlOpenDiff へ tabId を渡す")
    XCTAssertEqual(fake.openedDiffs.last?.path, "b.swift")
    XCTAssertEqual(fake.openedDiffs.last?.kind, .staged)
    XCTAssertEqual(
      fake.renamedWorkspaces.last?.workspaceId, renamed, "rename_workspace は workspaceId を渡す")
    XCTAssertEqual(fake.renamedWorkspaces.last?.name, "r", "rename_workspace は name を渡す")
    XCTAssertEqual(
      fake.workspaceRoots.last?.workspaceId, rooted, "set_workspace_root は workspaceId を渡す")
    XCTAssertEqual(
      fake.workspaceRoots.last?.rootPath, "/tmp/r", "set_workspace_root は rootPath を渡す")
    XCTAssertEqual(fake.removedWorkspaceIds, [removed], "remove_workspace は workspaceId を渡す")
    XCTAssertEqual(
      fake.activatedWorkspaceIds, [activated], "activate_workspace は workspaceId を渡す")
    XCTAssertEqual(
      fake.prompts.map(\.tabId), [fake.tabId], "prompt_agent は解決したタブを controlPromptAgent へ渡す")
  }
}
