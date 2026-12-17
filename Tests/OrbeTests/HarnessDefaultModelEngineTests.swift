import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessSession` 由来別初期モデル適用（既定・親継承の `.fallbackToCurrent` vs 明示の `.required`
/// fail-closed、応答破損・切断時の fail-closed）、および `WindowController` の制御 API・`orb config`・
/// 新規起動・再開起動への CLI 別既定モデル配線を守る。
///
/// 壊れると何が起きるか: 既定モデルの廃止で新規会話やモデル未指定の子が起動不能になる、
/// 逆に役割の明示モデルや応答破損・切断時に意図せずフォールバックして別モデルで走り出す、
/// 親がモデル項目を持たないときに割当なし子へ既定モデルが誤適用されて警告を量産する、
/// または再開会話の過去子モデルが上書きされたり新規子へ最新 WS 既定モデルが届かない。
@MainActor
final class HarnessDefaultModelEngineTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  /// 新規親の既定モデル適用・無効既定モデル時の自動フォールバック＋`.model(.fallback)` 記録・
  /// 明示 `options.model` 優先と無効時 fail-closed・既定由来でも応答破損／切断は fail-closed を検証する。
  func testRootInitialModelDefaultFallbackAndExplicitFailClosed() throws {
    // 1. 有効な CLI 別既定モデルが適用される。
    let validHub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, defaultModels: [.claude: "fake-large"]))
    }
    defer { Support.shutdown(validHub) }
    XCTAssertEqual(validHub.sessionSnapshot(id: "s1")?.model, "fake-large")
    XCTAssertFalse(hasFallbackEntry(in: validHub, sessionId: "s1"))

    // 2. 明示 options.model は defaultModels より優先される。
    let explicitWinsHub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, model: "fake-small", defaultModels: [.claude: "fake-large"]))
    }
    defer { Support.shutdown(explicitWinsHub) }
    XCTAssertEqual(explicitWinsHub.sessionSnapshot(id: "s1")?.model, "fake-small")

    // 3. 無効な既定モデルは CLI 既定へフォールバックし、.connected 直後に .model(.fallback) を記録する。
    let fallbackHub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, defaultModels: [.claude: "retired-model"]))
    }
    defer { Support.shutdown(fallbackHub) }
    assertFallbackOrder(
      in: fallbackHub, sessionId: "s1", requested: "retired-model", expectedActual: "fake-small")

    // 4. 明示 options.model が無効なら fail-closed で起動失敗する。
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await HarnessHub.start(
          Support.makeOptions(kind: .claude, model: "retired-explicit"))
      })

    // 5. 既定由来（.fallbackToCurrent）でも応答破損・切断はフォールバックせず接続失敗する。
    try assertDefaultModelFailsClosedOnCorruptOrDisconnect()
  }

  /// 子セッションで、役割モデル未指定＋有効／無効 `defaultModels` の適用／フォールバック継続と、
  /// 役割の明示モデル無効時の fail-closed 拒否・DB 非保存を検証する。
  func testChildInitialModelExplicitFailClosedVsDefaultFallback() throws {
    try Support.stageBundledOrbeMcp()
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "valid-default-worker", source: .user),
        assignment: HarnessRoleAssignment(kind: .codex, model: nil)))
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "retired-default-worker", source: .user),
        assignment: HarnessRoleAssignment(kind: .agy, model: nil)))
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "explicit-worker", source: .user),
        assignment: HarnessRoleAssignment(kind: .codex, model: "nonexistent-explicit")))

    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude,
          defaultModels: [.codex: "fake-large", .agy: "retired-agy-default"],
          contextProvider: provider,
          store: store))
    }
    defer { Support.shutdown(hub) }

    // 1. 役割モデル未指定 + 有効 defaultModels[codex] → fake-large を適用しフォールバックなし。
    hub.submitHuman(
      try Support.toolLine("Agent", ["role": "valid-default-worker", "prompt": "!say ok-valid"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.model, "fake-large")
    XCTAssertFalse(hasFallbackEntry(in: hub, sessionId: "s2"))

    // 2. 役割モデル未指定 + 無効 defaultModels[agy] → フォールバック警告を記録して続行。
    hub.submitHuman(
      try Support.toolLine(
        "Agent", ["role": "retired-default-worker", "prompt": "!say ok-fallback"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)
    XCTAssertEqual(hub.sessionSnapshot(id: "s3")?.model, "fake-small")
    XCTAssertTrue(
      hasFallbackEntry(in: hub, sessionId: "s3", requested: "retired-agy-default"),
      "既定由来の子はフォールバック警告を記録して続行する")

    // 3. 役割の明示モデル無効 → fail-closed で子接続失敗・親へ childFailed 報告・DB 非保存。
    hub.submitHuman(
      try Support.toolLine("Agent", ["role": "explicit-worker", "prompt": "!say should-fail"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 6)
    XCTAssertEqual(hub.sessionSnapshot(id: "s4")?.isConnected, false)
    XCTAssertTrue(hasChildFailedDelivery(in: hub, childId: "s4"))
    let saved = try store.loadConversation(id: hub.conversationId)
    XCTAssertFalse(
      saved.sessions.contains { $0.id == "s4" }, "初回接続失敗した明示モデル子は DB に保存しない")
  }

  /// 役割割当なしの子セッションで、親がモデル項目不在（`currentModel == nil`）のときは
  /// `defaultModels` で上書きせず適用省略し、親モデルが子側選択肢外のときは `.fallbackToCurrent` で
  /// フォールバック継続することを検証する。
  func testUnassignedChildInheritsParentModelWithoutDefaultOverrideAndFallbacksWhenUnavailable()
    throws
  {
    try Support.stageBundledOrbeMcp()
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      HarnessRoleDefinition(
        identity: .init(name: "unassigned-worker", source: .user),
        assignment: nil))

    // 1. 親がモデル項目不在（currentModel == nil）でも defaultModels で上書きせず .fallback 警告を出さない。
    let noModelScript = try makeModelBehaviorScript(name: "unassigned_no_model.py")
    let noModelHub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude,
          defaultModels: [.claude: "retired-default"],
          launcher: { _ in HarnessAdapterCommand(executable: noModelScript, arguments: ["no-opt"])
          },
          contextProvider: provider))
    }
    defer { Support.shutdown(noModelHub) }
    XCTAssertNil(noModelHub.sessionSnapshot(id: "s1")?.model)
    noModelHub.submitHuman("SPAWN:unassigned-worker")
    Support.waitForOutcomes(in: noModelHub, sessionId: "s1", atLeast: 2)
    XCTAssertNil(noModelHub.sessionSnapshot(id: "s2")?.model)
    XCTAssertFalse(
      hasFallbackEntry(in: noModelHub, sessionId: "s2"),
      "親が nil の割当なし子へ defaultModels を誤適用して .fallback 警告を出さない")

    // 2. 親モデル（fake-large）が子側選択肢外でも .fallbackToCurrent でフォールバック継続する。
    var launchCount = 0
    let inheritFallbackHub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude,
          defaultModels: [.claude: "fake-large"],
          launcher: { kind in
            launchCount += 1
            if launchCount == 1 { return try Support.fakeLauncher()(kind) }
            return HarnessAdapterCommand(executable: noModelScript, arguments: ["child-only"])
          },
          contextProvider: provider))
    }
    defer { Support.shutdown(inheritFallbackHub) }
    XCTAssertEqual(inheritFallbackHub.sessionSnapshot(id: "s1")?.model, "fake-large")
    inheritFallbackHub.submitHuman(
      try Support.toolLine("Agent", ["role": "unassigned-worker", "prompt": "run"]))
    Support.waitForOutcomes(in: inheritFallbackHub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(inheritFallbackHub.sessionSnapshot(id: "s2")?.model, "child-only")
    XCTAssertTrue(
      hasFallbackEntry(in: inheritFallbackHub, sessionId: "s2", requested: "fake-large"),
      "親モデル継承が子側選択肢外でもフォールバックして続行する")
  }

  private func assertDefaultModelFailsClosedOnCorruptOrDisconnect() throws {
    let script = try makeModelBehaviorScript(name: "default_model_fault.py")
    for mode in ["bad-resp", "disconnect"] {
      XCTAssertThrowsError(
        try Support.awaitMain {
          try await HarnessHub.start(
            Support.makeOptions(
              kind: .claude,
              defaultModels: [.claude: "m2"],
              launcher: { _ in HarnessAdapterCommand(executable: script, arguments: [mode]) }))
        },
        "既定由来でも \(mode) はフォールバックせず fail-closed で接続失敗する")
    }
  }

  private func assertFallbackOrder(
    in hub: HarnessHub, sessionId: String, requested: String, expectedActual: String
  ) {
    XCTAssertEqual(hub.sessionSnapshot(id: sessionId)?.model, expectedActual)
    let entries = hub.entries(forSession: sessionId)
    XCTAssertGreaterThanOrEqual(entries.count, 2)
    guard case .connected(let connected) = entries[0],
      case .model(let fallback) = entries[1]
    else {
      return XCTFail("期待順序 [.connected, .model(.fallback)] と一致しない: \(entries)")
    }
    XCTAssertEqual(connected.model, expectedActual)
    XCTAssertEqual(fallback.result, .fallback)
    XCTAssertEqual(fallback.requested, requested)
    XCTAssertEqual(fallback.current, expectedActual)
  }

  func hasFallbackEntry(
    in hub: HarnessHub, sessionId: String, requested: String? = nil
  ) -> Bool {
    hub.entries(forSession: sessionId).contains { entry in
      guard case .model(let m) = entry, m.result == .fallback else { return false }
      return requested == nil || m.requested == requested
    }
  }

  private func hasChildFailedDelivery(in hub: HarnessHub, childId: String) -> Bool {
    hub.entries(forSession: "s1").contains { entry in
      guard case .delivered(let items) = entry else { return false }
      return items.contains { $0.kind == .childFailed && $0.summary.contains(childId) }
    }
  }

  private func makeModelBehaviorScript(name: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: name,
      body: """
        import json, socket, sys
        mode = sys.argv[1]
        mode_opt = \(HarnessTestSupport.defaultModeConfigOptionPython)
        if mode == "no-opt":
          opts = [mode_opt]
        elif mode == "child-only":
          opts = [mode_opt, {"id": "model", "name": "Model", "category": "model", "type": "select",
            "currentValue": "child-only", "options": [{"value": "child-only", "name": "Child"}]}]
        else:
          opts = [mode_opt, {"id": "model", "name": "Model", "category": "model", "type": "select",
            "currentValue": "m1",
            "options": [{"value": "m1", "name": "M1"}, {"value": "m2", "name": "M2"}]}]
        mcp_sock = None
        def send(obj): print(json.dumps(obj), flush=True)
        def call_agent(role):
          s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(5); s.connect(mcp_sock)
          req = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                 "params": {"name": "Agent", "arguments": {"role": role, "prompt": "run"}}}
          s.sendall((json.dumps(req) + "\\n").encode()); buf = b""
          while not buf.endswith(b"\\n"):
            c = s.recv(4096)
            if not c: break
            buf += c
          s.close()
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m == "session/new":
            servers = msg.get("params", {}).get("mcpServers", [])
            if servers: mcp_sock = servers[0]["args"][1]
            send({"jsonrpc": "2.0", "id": mid,
                  "result": {"sessionId": "s-beh", "configOptions": opts}})
          elif m == "session/set_config_option":
            cid = msg["params"]["configId"]
            if cid == "model" and mode == "bad-resp":
              send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": "corrupt"}})
            elif cid == "model" and mode == "disconnect":
              sys.exit(1)
            else:
              for opt in opts:
                if opt["id"] == cid:
                  opt["currentValue"] = msg["params"]["value"]
              send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": opts}})
          elif m == "session/prompt":
            text = "".join(
              b.get("text", "") for b in msg.get("params", {}).get("prompt", [])
              if isinstance(b, dict) and b.get("type") == "text")
            if text.startswith("SPAWN:") and mcp_sock:
              call_agent(text.split(":", 1)[1].strip())
            send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
        """
    )
  }
}
