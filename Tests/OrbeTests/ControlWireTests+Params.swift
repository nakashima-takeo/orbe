import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {

  func validRequests(_ fake: FakeControlTarget)
    -> [(method: String, params: [String: Any])]
  {
    let tab = fake.tabId
    let ws = Self.workspace
    return [
      ("list_workspaces", [:]),
      ("list_tabs", ["workspaceId": ws]),
      ("list_agents", ["workspaceId": ws]),
      ("get_tab_text", ["tabId": tab]),
      ("send_text", ["tabId": tab, "text": "hello"]),
      ("send_key", ["tabId": tab, "key": "ctrl+c"]),
      ("spawn", ["workspaceId": ws, "cwd": "/tmp/cwd", "command": "zsh -l", "select": false]),
      ("spawn_agent", ["command": "codex", "workspaceId": ws, "cwd": "/tmp/cwd"]),
      (
        "resume_agent",
        ["command": "codex", "sessionId": "sess-1", "workspaceId": ws, "cwd": "/tmp/cwd"]
      ),
      ("activate_workspace", ["workspaceId": ws]),
      ("prompt_agent", ["tabId": tab, "text": "hello", "timeoutMs": 10]),
      ("config_list", ["workspaceId": ws]),
      ("config_set", ["key": "font-size", "value": 14, "scope": "workspace", "workspaceId": ws]),
      ("create_workspace", ["name": "wsp", "rootPath": "/tmp/root"]),
      ("rename_workspace", ["workspaceId": ws, "name": "renamed"]),
      ("set_workspace_root", ["workspaceId": ws, "rootPath": "/tmp/root2"]),
      ("remove_workspace", ["workspaceId": ws]),
      ("focus_tab", ["tabId": 8]),
      ("close_tab", ["tabId": 9]),
      ("open_file", ["tabId": 8, "path": "/tmp/f.txt"]),
      ("open_diff", ["tabId": 8, "path": "/tmp/f.txt", "kind": "workingTree"]),
      (
        "report_agent",
        [
          "tabId": tab, "agent": "claude", "state": "waiting",
          "sessionId": "sess-9", "message": "続けますか", "messageSource": "tool",
          "reason": "other",
        ]
      ),
      ("completion_accept", ["tabId": tab]),
      ("session_log", ["since": "2026-01-01T00:00:00.000Z", "limit": 10]),
      ("restore_sessions", ["sessionIds": ["sess-1"]]),
    ] + harnessRequests + jobRequests + jobRunRequests
  }

  func fixtures(_ fake: FakeControlTarget) -> [String: [String: Any]] {
    Dictionary(uniqueKeysWithValues: validRequests(fake).map { ($0.method, $0.params) })
  }

  struct RequiredParam {
    let method: String
    let key: String
    let code: Int
  }

  var requiredParams: [RequiredParam] {
    [
      RequiredParam(method: "get_tab_text", key: "tabId", code: -32004),
      RequiredParam(method: "send_text", key: "tabId", code: -32004),
      RequiredParam(method: "send_text", key: "text", code: -32602),
      RequiredParam(method: "send_key", key: "tabId", code: -32004),
      RequiredParam(method: "send_key", key: "key", code: -32602),
      RequiredParam(method: "activate_workspace", key: "workspaceId", code: -32602),
      RequiredParam(method: "prompt_agent", key: "tabId", code: -32602),
      RequiredParam(method: "prompt_agent", key: "text", code: -32602),
      RequiredParam(method: "resume_agent", key: "command", code: -32602),
      RequiredParam(method: "resume_agent", key: "sessionId", code: -32602),
      RequiredParam(method: "report_agent", key: "tabId", code: -32004),
      RequiredParam(method: "report_agent", key: "agent", code: -32602),
      RequiredParam(method: "report_agent", key: "state", code: -32602),
      RequiredParam(method: "focus_tab", key: "tabId", code: -32602),
      RequiredParam(method: "close_tab", key: "tabId", code: -32602),
      RequiredParam(method: "open_file", key: "tabId", code: -32602),
      RequiredParam(method: "open_file", key: "path", code: -32602),
      RequiredParam(method: "open_diff", key: "tabId", code: -32602),
      RequiredParam(method: "open_diff", key: "path", code: -32602),
      RequiredParam(method: "open_diff", key: "kind", code: -32602),
      RequiredParam(method: "config_set", key: "key", code: -32602),
      RequiredParam(method: "config_set", key: "value", code: -32602),
      RequiredParam(method: "config_set", key: "scope", code: -32602),
      RequiredParam(method: "create_workspace", key: "name", code: -32602),
      RequiredParam(method: "rename_workspace", key: "workspaceId", code: -32602),
      RequiredParam(method: "rename_workspace", key: "name", code: -32602),
      RequiredParam(method: "set_workspace_root", key: "workspaceId", code: -32602),
      RequiredParam(method: "set_workspace_root", key: "rootPath", code: -32602),
      RequiredParam(method: "remove_workspace", key: "workspaceId", code: -32602),
      RequiredParam(method: "completion_accept", key: "tabId", code: -32004),
      RequiredParam(method: "restore_sessions", key: "sessionIds", code: -32602),
      RequiredParam(method: "harness_plugin_set", key: "plugin", code: -32602),
      RequiredParam(method: "harness_plugin_set", key: "enabled", code: -32602),
      RequiredParam(method: "harness_plugin_set", key: "scope", code: -32602),
      RequiredParam(method: "harness_priority_set", key: "chain", code: -32602),
      RequiredParam(method: "harness_priority_set", key: "scope", code: -32602),
      RequiredParam(method: "harness_trust_revoke", key: "path", code: -32602),
      RequiredParam(method: "calendar_set", key: "definition", code: -32602),
      RequiredParam(method: "calendar_delete", key: "calendarId", code: -32602),
      RequiredParam(method: "job_resource_set", key: "name", code: -32602),
      RequiredParam(method: "job_resource_set", key: "capacity", code: -32602),
      RequiredParam(method: "job_resource_delete", key: "name", code: -32602),
      RequiredParam(method: "job_get", key: "workspaceId", code: -32602),
      RequiredParam(method: "job_get", key: "jobId", code: -32602),
      RequiredParam(method: "job_set", key: "workspaceId", code: -32602),
      RequiredParam(method: "job_set", key: "definition", code: -32602),
      RequiredParam(method: "job_dry_run", key: "workspaceId", code: -32602),
      RequiredParam(method: "job_dry_run", key: "definition", code: -32602),
      RequiredParam(method: "job_operate", key: "workspaceId", code: -32602),
      RequiredParam(method: "job_operate", key: "jobId", code: -32602),
      RequiredParam(method: "job_operate", key: "action", code: -32602),
      RequiredParam(method: "job_export", key: "workspaceId", code: -32602),
      RequiredParam(method: "job_import", key: "workspaceId", code: -32602),
      RequiredParam(method: "job_import", key: "bundle", code: -32602),
    ] + requiredJobRunParams
  }

  func testRequiredParamNamesAreFixed() throws {
    try storeJobs()
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    registerJobTargets(on: wire)
    let fixtures = fixtures(fake)
    var id = 0

    let methods = Dictionary(grouping: requiredParams, by: \.method).sorted { $0.key < $1.key }
    for (method, specs) in methods {
      guard let full = fixtures[method] else {
        XCTFail("\(method) の正しい params 一式が表に無い")
        continue
      }
      id += 1
      let accepted = wire.request(id: id, method: method, params: full)
      XCTAssertNil(
        accepted?["error"],
        "\(method) は正しいキー名（\(full.keys.sorted().joined(separator: ", "))）で成功する"
          + "——サーバ側だけキーを改名するとここが落ちる")

      for spec in specs {
        id += 1
        var dropped = full
        dropped[spec.key] = nil
        XCTAssertEqual(
          errorCode(wire.request(id: id, method: method, params: dropped)), spec.code,
          "\(method) から \(spec.key) を落とすと \(spec.code)")
      }
    }
  }

  func testUnparsableKeySpecIsRejected() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    XCTAssertEqual(
      errorCode(
        wire.request(id: 1, method: "send_key", params: ["tabId": fake.tabId, "key": "nosuchkey"])),
      -32602, "解けないキー指定は -32602（無視して ok を返さない）")
  }

  func testOpenDiffRejectsAnUnknownKindAndAnEmptyPath() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let refused: [(params: [String: Any], message: String)] = [
      (
        ["tabId": 8, "path": "a.swift", "kind": "head"], "invalid kind: pass workingTree or staged"
      ),
      (
        ["tabId": 8, "path": "a.swift", "kind": "allChanges"],
        "invalid kind: pass workingTree or staged"
      ),
      (["tabId": 8, "path": "", "kind": "staged"], "missing path"),
    ]
    for (index, entry) in refused.enumerated() {
      let response = wire.request(id: index, method: "open_diff", params: entry.params)
      XCTAssertEqual(errorCode(response), -32602, entry.message)
      XCTAssertEqual(
        (response?["error"] as? [String: Any])?["message"] as? String, entry.message)
    }
    XCTAssertTrue(fake.openedDiffs.isEmpty, "断った要求は target へ届かない")
  }

  func testOpenDiffOverWireRejectsNulPathBeforeTabResolution() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    defer { MainActor.assumeIsolated { wc.finalizeHarnessForTermination() } }
    let tabId = try XCTUnwrap(wc.controlListTabs(workspaceId: nil).get()[0]["tabId"] as? Int)
    let wire = startWire(target: wc, withJobs: false)

    struct WireNulCase {
      let id: Int
      let tabId: Int
      let path: String
      let label: String
    }
    let cases = [
      WireNulCase(id: 1, tabId: tabId, path: "a.txt\0extra", label: "実タブの中間 NUL"),
      WireNulCase(id: 2, tabId: tabId, path: "a.txt\0", label: "実タブの末尾 NUL"),
      WireNulCase(
        id: 3, tabId: 999_999, path: "a.txt\0extra",
        label: "未知タブの中間 NUL は -32004 より先に -32602"),
      WireNulCase(
        id: 4, tabId: 999_999, path: "a.txt\0",
        label: "未知タブの末尾 NUL は -32004 より先に -32602"),
    ]
    for entry in cases {
      let response = wire.request(
        id: entry.id, method: "open_diff",
        params: ["tabId": entry.tabId, "path": entry.path, "kind": "workingTree"])
      XCTAssertEqual(errorCode(response), -32602, entry.label)
      XCTAssertEqual(
        (response?["error"] as? [String: Any])?["message"] as? String,
        "invalid path: must not contain NUL", entry.label)
      XCTAssertNil(response?["result"], entry.label)
    }

    let rawNulLine =
      #"{"jsonrpc":"2.0","id":5,"method":"open_diff","#
      + #""params":{"tabId":999999,"path":"a.txt\u0000extra","kind":"workingTree"}}"# + "\n"
    wire.sendRaw(Data(rawNulLine.utf8))
    let rawResponse = wire.nextResponse()
    XCTAssertEqual(rawResponse?["id"] as? Int, 5)
    XCTAssertEqual(errorCode(rawResponse), -32602, "生 JSON の \\u0000 も -32602")
    XCTAssertEqual(
      (rawResponse?["error"] as? [String: Any])?["message"] as? String,
      "invalid path: must not contain NUL")

    let unknownTabResponse = wire.request(
      id: 6, method: "open_diff",
      params: ["tabId": 999_999, "path": "a.txt", "kind": "workingTree"])
    XCTAssertEqual(errorCode(unknownTabResponse), -32004, "対: NUL を含まない未知タブは -32004")
  }

  func testConfigSetAcceptsNullValueAsUnset() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "config_set",
      params: ["key": "font-size", "value": NSNull(), "scope": "global"])

    XCTAssertNil(response?["error"], "value: null は解除として受理する（欠落扱いにしない）")
    XCTAssertTrue(fake.configSets.last?.value is NSNull, "null は NSNull のまま target へ届く")
  }

  func testReportAgentOptionalParamsReachTarget() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    _ = wire.request(
      id: 1, method: "report_agent",
      params: [
        "tabId": fake.tabId, "agent": "claude", "state": "waiting",
        "sessionId": "sess-9", "message": "続けますか", "messageSource": "tool", "reason": "other",
      ])

    let reported = fake.reportedAgents.last
    XCTAssertEqual(reported?.tabId, fake.tabId, "tabId が指すタブへ適用する")
    XCTAssertEqual(reported?.agent, "claude", "agent が名前どおり届く")
    XCTAssertEqual(reported?.state, "waiting", "state が名前どおり届く")
    XCTAssertEqual(reported?.sessionId, "sess-9", "sessionId が名前どおり届く")
    XCTAssertEqual(reported?.messageText, "続けますか", "message は AgentMessage.text へ畳まれる")
    XCTAssertEqual(
      reported?.messageSource, "tool",
      "messageSource は AgentMessage.source へ畳まれる。-32602 ガードが無く欠落しても目に見えないため、"
        + "この経路以外にこの語を固定する手段が無い（#50 が名指しした穴）")
    XCTAssertEqual(reported?.reason, "other", "reason が名前どおり届く（セッションログの closed に載る語）")
  }

  func testSpawnOptionalParamsReachTarget() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let workspace = UUID()

    let response = wire.request(
      id: 1, method: "spawn",
      params: [
        "workspaceId": workspace.uuidString, "cwd": "/tmp/cwd", "command": "zsh -l",
        "select": false,
      ])

    XCTAssertEqual(
      (response?["result"] as? [String: Any])?["tabId"] as? Int, fake.spawnedTabId,
      "戻りは新タブ ID を tabId で返す")
    let spawn = fake.spawns.last
    XCTAssertEqual(spawn?.workspaceId, workspace, "workspaceId が名前どおり届く")
    XCTAssertEqual(spawn?.cwd, "/tmp/cwd", "cwd が名前どおり届く")
    XCTAssertEqual(spawn?.command, "zsh -l", "command が名前どおり届く")
    XCTAssertEqual(spawn?.selects, false, "select が名前どおり届く")
  }

  func testSpawnSelectDefaultsToTrueAndRejectsNonBool() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    XCTAssertNil(errorCode(wire.request(id: 1, method: "spawn")), "select 省略で成功する")
    XCTAssertEqual(fake.spawns.last?.selects, true, "select 省略は選ぶ")
    XCTAssertEqual(
      errorCode(wire.request(id: 2, method: "spawn", params: ["select": 0])), -32602,
      "数は真偽値として受けない")
    XCTAssertEqual(fake.spawns.count, 1, "弾いた spawn は target へ届かない")
  }

  func testActivateUnknownWorkspaceIsNotFound() {
    let fake = FakeControlTarget()
    fake.activateResult = nil
    let wire = startWire(target: fake)

    XCTAssertEqual(
      errorCode(
        wire.request(
          id: 1, method: "activate_workspace", params: ["workspaceId": UUID().uuidString])),
      -32004, "未知 workspace は -32004")
  }

  func testConfigWorkspaceIdReachesTarget() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let (setIn, listedIn) = (UUID(), UUID())

    _ = wire.request(
      id: 1, method: "config_set",
      params: [
        "key": "font-size", "value": 14, "scope": "workspace", "workspaceId": setIn.uuidString,
      ])
    _ = wire.request(id: 2, method: "config_list", params: ["workspaceId": listedIn.uuidString])
    _ = wire.request(id: 3, method: "config_list")

    let set = fake.configSets.last
    XCTAssertEqual(set?.key, "font-size", "key が名前どおり届く")
    XCTAssertEqual(set?.value as? Int, 14, "value が名前どおり届く（型も保つ）")
    XCTAssertEqual(set?.scope, "workspace", "scope が名前どおり届く")
    XCTAssertEqual(set?.workspaceId, setIn, "config_set の workspaceId が名前どおり届く")
    XCTAssertEqual(
      fake.configLists, [listedIn, nil], "config_list の workspaceId は省略で nil（アクティブ WS）")
  }

  func testCreateWorkspaceRootPathReachesTarget() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    _ = wire.request(
      id: 1, method: "create_workspace", params: ["name": "a", "rootPath": "/tmp/r"])
    _ = wire.request(id: 2, method: "create_workspace", params: ["name": "b"])

    XCTAssertEqual(fake.createdWorkspaces.map(\.name), ["a", "b"], "name が名前どおり届く")
    XCTAssertEqual(
      fake.createdWorkspaces.map(\.rootPath), ["/tmp/r", nil],
      "rootPath が名前どおり届き、省略は nil（アクティブタブ cwd 導出へ委ねる）")
  }
}
