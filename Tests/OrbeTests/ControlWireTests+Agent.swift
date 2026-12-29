import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {
  func testSpawnAgentOptionalParamsReachTarget() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let workspace = UUID()

    _ = wire.request(
      id: 1, method: "spawn_agent",
      params: [
        "command": "codex", "workspaceId": workspace.uuidString, "cwd": "/tmp/cwd",
        "prompt": "first input",
      ])
    let spawn = fake.agentSpawns.last
    XCTAssertEqual(spawn?.command, "codex", "command が名前どおり届く")
    XCTAssertEqual(spawn?.workspaceId, workspace, "workspaceId が名前どおり届く")
    XCTAssertEqual(spawn?.cwd, "/tmp/cwd", "cwd が名前どおり届く")
    XCTAssertEqual(spawn?.prompt, "first input", "prompt が名前どおり届く")

    _ = wire.request(id: 2, method: "spawn_agent")
    XCTAssertNil(fake.agentSpawns.last?.command, "command 省略は nil のまま target へ渡る（デフォルト解決）")
    XCTAssertNil(fake.agentSpawns.last?.prompt, "prompt 省略は nil のまま target へ渡る")

    XCTAssertEqual(
      errorCode(wire.request(id: 3, method: "spawn_agent", params: ["command": 42])), -32602,
      "非文字列の command は省略と同じにしない")
  }

  func testResumeAgentPassesCommandAndSessionIdToTarget() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let workspace = UUID()

    let response = wire.request(
      id: 1, method: "resume_agent",
      params: [
        "command": "codex", "sessionId": "sess-42", "workspaceId": workspace.uuidString,
        "cwd": "/tmp/resume",
      ])
    XCTAssertEqual(fake.agentSpawns.last?.command, "codex", "command が名前どおり届く")
    XCTAssertEqual(fake.agentSpawns.last?.sessionId, "sess-42", "sessionId が名前どおり届く")
    XCTAssertEqual(fake.agentSpawns.last?.workspaceId, workspace, "workspaceId が名前どおり届く")
    XCTAssertEqual(fake.agentSpawns.last?.cwd, "/tmp/resume", "cwd が名前どおり届く")
    XCTAssertNil(
      (response?["result"] as? [String: Any])?["sessionId"],
      "渡した sessionId を反響しない（実 ID の出所は list_tabs の agentSessionId）")
  }

  func testListAgentsWorkspaceIdAndCustomAgentLaunchReachWire() throws {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let workspace = UUID()

    _ = wire.request(id: 1, method: "list_agents", params: ["workspaceId": workspace.uuidString])
    _ = wire.request(id: 2, method: "list_agents")
    XCTAssertEqual(fake.agentLists, [workspace, nil], "list_agents の workspaceId は指定/省略どおり届く")

    fake.customAgentLaunch = { tabId, command in
      AgentLaunch(
        tabId: tabId, workspaceId: workspace,
        agent: ResolvedAgent(
          command: command, source: .custom(command: "ENV=1 codex --no-daemon", detectedPath: nil)))
    }
    let spawned = try XCTUnwrap(
      wire.request(id: 3, method: "spawn_agent", params: ["command": "codex"])?["result"]
        as? [String: Any])
    let spawnedAgent = try XCTUnwrap(spawned["agent"] as? [String: Any])
    XCTAssertEqual(spawnedAgent["command"] as? String, "codex")
    XCTAssertTrue(spawnedAgent["path"] is NSNull, "PATH 未検出カスタムは path: null")
    XCTAssertEqual(spawnedAgent["launchCommand"] as? String, "ENV=1 codex --no-daemon")

    fake.customAgentLaunch = { tabId, command in
      AgentLaunch(
        tabId: tabId, workspaceId: workspace, command: command, agent: nil, readyAsOpened: true)
    }
    let reused = try XCTUnwrap(
      wire.request(
        id: 4, method: "resume_agent",
        params: ["command": "claude", "sessionId": "sess-1"])?["result"] as? [String: Any])
    let reusedAgent = try XCTUnwrap(reused["agent"] as? [String: Any])
    XCTAssertEqual(reusedAgent["command"] as? String, "claude")
    XCTAssertTrue(reusedAgent["path"] is NSNull, "既存ライブタブ再解決不能時は path: null")
    XCTAssertNil(reusedAgent["launchCommand"], "再解決不能時は launchCommand を載せない")
    XCTAssertEqual(reused["ready"] as? Bool, true)
  }

  func testResumeAgentRejectsUnsafeSessionIdBeforeReachingTarget() {
    let noWindow = startWireWithoutTarget()
    let noWinRes = noWindow.request(
      id: 1, method: "resume_agent",
      params: ["command": "claude", "sessionId": "--dangerously-skip-permissions"])
    XCTAssertEqual(errorCode(noWinRes), -32602, "ウィンドウ未接続でも制御キュー上で拒否する")
    XCTAssertEqual(
      (noWinRes?["error"] as? [String: Any])?["message"] as? String, "invalid sessionId")
    noWindow.teardown()

    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    for (index, bad) in ["", "-", "-r", "--dangerously-skip-permissions", "a;b"].enumerated() {
      let res = wire.request(
        id: index + 1, method: "resume_agent",
        params: ["command": "claude", "sessionId": bad])
      XCTAssertEqual(errorCode(res), -32602, bad)
      XCTAssertEqual((res?["error"] as? [String: Any])?["message"] as? String, "invalid sessionId")
    }
    XCTAssertTrue(fake.agentSpawns.isEmpty, "プロトコル層で拒否し target へ渡さない")
  }

  func testReportAgentRejectsUnsafeSessionIdFollowingWindowVerbValidationOrder() {
    let noWindow = startWireWithoutTarget()
    let noWinRes = noWindow.request(
      id: 1, method: "report_agent",
      params: ["tabId": 1, "agent": "claude", "state": "idle", "sessionId": "--bad"])
    XCTAssertEqual(errorCode(noWinRes), -32000)
    noWindow.teardown()

    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let typeErr = wire.request(
      id: 2, method: "report_agent",
      params: ["tabId": 9999, "agent": "claude", "state": "idle", "sessionId": 123])
    XCTAssertEqual(errorCode(typeErr), -32602, "型検証は未知 tabId より先")

    let unknownTab = wire.request(
      id: 3, method: "report_agent",
      params: ["tabId": 9999, "agent": "claude", "state": "idle", "sessionId": "--bad"])
    XCTAssertEqual(errorCode(unknownTab), -32004, "tabId 解決は値検証より先")

    let missingState = wire.request(
      id: 4, method: "report_agent",
      params: ["tabId": fake.harnessTabId, "agent": "claude", "sessionId": "--bad"])
    XCTAssertEqual(errorCode(missingState), -32602)
    XCTAssertEqual(
      (missingState?["error"] as? [String: Any])?["message"] as? String, "missing agent/state")

    let harnessUnsafe = wire.request(
      id: 5, method: "report_agent",
      params: [
        "tabId": fake.harnessTabId, "agent": "claude", "state": "idle", "sessionId": "--bad",
      ])
    XCTAssertEqual(errorCode(harnessUnsafe), -32602, "sessionId 値検証は端末本体要求より先")
    XCTAssertEqual(
      (harnessUnsafe?["error"] as? [String: Any])?["message"] as? String, "invalid sessionId")

    for (offset, bad) in ["", "-", "-r", "--dangerously-skip-permissions", "a b"].enumerated() {
      let res = wire.request(
        id: 10 + offset, method: "report_agent",
        params: ["tabId": fake.tabId, "agent": "claude", "state": "idle", "sessionId": bad])
      XCTAssertEqual(errorCode(res), -32602, bad)
      XCTAssertEqual((res?["error"] as? [String: Any])?["message"] as? String, "invalid sessionId")
    }
    XCTAssertTrue(fake.reportedAgents.isEmpty, "拒否した報告は target へ適用しない")
  }
}
