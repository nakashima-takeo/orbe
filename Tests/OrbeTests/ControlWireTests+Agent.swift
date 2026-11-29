import Foundation
import XCTest

@testable import Orbe

/// エージェント起動 2 メソッド（`spawn_agent` / `resume_agent`）の params と応答を wire 上で固定する。
///
/// method 名・必須 param・ドメイン失敗の素通しは `+Params` / `+Methods` の共有表が持ち、ここは
/// **ガードの無い optional の到達**と**戻り値に sessionId を含めないこと**という、この 2 つに固有の
/// 契約だけを見る。どちらも表では観測できない（届かなくてもエラーにならない・余分なキーがあっても
/// エラーにならない）。
extension ControlWireTests {
  /// `spawn_agent` の optional 4 件が名前どおり target へ届く（`command` にもガードが無い＝
  /// 省略を「デフォルトを解け」の意味として target へ渡すため、ここでしか到達を観測できない）。
  /// `command` に非文字列を渡した形だけは「省略」と同じにせず -32602 で弾く——通すと、指定した
  /// のとは違う（デフォルトの）agent が黙って起きる。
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

  /// `resume_agent` は `sessionId` を反響せず、4 つの param を名前どおり target へ渡す。
  /// `cwd` はガードが無いので、到達を観測できるのはここだけ。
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

  /// `list_agents` の optional `workspaceId` が省略=nil／指定=UUID で target へ届き、
  /// `spawn_agent` / `resume_agent` の応答 `agent` が PATH 未検出カスタム（`path: null`, `launchCommand`）
  /// と既存ライブタブ再解決不能時（`path: null`, `launchCommand` なし）をそのまま wire に載せる。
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
}
