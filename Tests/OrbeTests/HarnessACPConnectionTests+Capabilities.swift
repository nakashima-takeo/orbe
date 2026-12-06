import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessACPConnection` の capability 検査・`systemPrompt` 追記優先順・モデル解決・3 CLI 差異を守る。
extension HarnessACPConnectionTests {
  private struct CapabilityCase {
    let name: String
    let resultJSON: String
    let expected: HarnessACPError
  }

  /// 必須 capability 欠落や `Bool`/`Int` 混同時は起動を拒否し、子プロセスを回収して `onExit` を発火しない。
  func testHandshakeRejectsMissingOrInvalidCapabilitiesAndReapsChild() throws {
    let cases = [
      CapabilityCase(
        name: "no_resume",
        resultJSON:
          #"{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"systemPrompt":{}}}}"#,
        expected: .unsupportedCapability(.resume)
      ),
      CapabilityCase(
        name: "no_system_prompt",
        resultJSON:
          #"{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{}}}}"#,
        expected: .unsupportedCapability(.systemPromptAppend)
      ),
      CapabilityCase(
        name: "bool_protocol_version",
        resultJSON:
          #"{"protocolVersion":true,"agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}"#,
        expected: .unsupportedProtocolVersion(.bool(true))
      ),
      CapabilityCase(
        name: "int_antigravity_append",
        resultJSON:
          #"{"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"resume":{}},"#
          + #""_meta":{"antigravity":{"systemPrompt":{"append":1}}}}}"#,
        expected: .unsupportedCapability(.systemPromptAppend)
      ),
    ]
    for item in cases {
      try assertCapabilityRejected(item)
    }
  }

  /// 両 capability 併存時は `.standard` を優先し、標準欠落時は `.antigravityMeta` を `_meta` へ共存マージする。
  func testSystemPromptDeliveryPreferenceAndAntigravityFallback() throws {
    let antigravityDump = TestScratch.caseDir.appendingPathComponent("agy-session.json").path
    let fallbackConn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          kind: .claude,
          arguments: ["--system-prompt-mode", "antigravity", "--dump-session", antigravityDump],
          systemPrompt: "追加指示"
        ),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(fallbackConn) }
    XCTAssertEqual(fallbackConn.info.systemPromptDelivery, .antigravityMeta)
    let fallbackParams = try HarnessTestSupport.readJSON(atPath: antigravityDump)["params"]
    XCTAssertNil(fallbackParams?["systemPrompt"])
    XCTAssertEqual(
      fallbackParams?["_meta"]?["antigravity"]?["systemPrompt"]?["append"]?.stringValue,
      "追加指示"
    )
    XCTAssertNotNil(
      fallbackParams?["_meta"]?["claudeCode"]?["options"]?["disallowedTools"],
      "antigravity systemPrompt 追記で CLI 固有 _meta が上書き消失しない"
    )

    let bothDump = TestScratch.caseDir.appendingPathComponent("both-session.json").path
    let bothScript = try makeBothSystemPromptCapsScript(dumpPath: bothDump)
    let bothConn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(kind: .agy, executable: bothScript, systemPrompt: "標準優先"),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(bothConn) }
    XCTAssertEqual(bothConn.info.systemPromptDelivery, .standard)
    let bothParams = try HarnessTestSupport.readJSON(atPath: bothDump)
    XCTAssertEqual(bothParams["systemPrompt"]?["mode"]?.stringValue, "append")
    XCTAssertEqual(
      bothParams["systemPrompt"]?["content"]?.arrayValue?.first?["text"]?.stringValue,
      "標準優先"
    )
    XCTAssertNil(bothParams["_meta"])
  }

  /// モデル候補のグループ展開・別名正規化・非 `select` 無視・任意 `configId`・省略応答時の先行キャッシュ維持。
  func testModelConfigOptionsDynamicResolutionAndCachePreservation() throws {
    let grouped = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: ["--grouped-models"], initialModel: "large"),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(grouped) }
    XCTAssertEqual(grouped.info.initialModel?.requested, "large")
    XCTAssertEqual(grouped.info.initialModel?.actual, "fake-large")
    XCTAssertEqual(grouped.modelChoice()?.options.map(\.value), ["fake-small", "fake-large"])

    let recordedConfigId = TestScratch.caseDir.appendingPathComponent("config-id.json").path
    let customScript = try makeCustomConfigScript(recordPath: recordedConfigId)
    let custom = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(executable: customScript),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(custom) }
    XCTAssertEqual(custom.modelChoice()?.configId, "custom-model-id")
    XCTAssertEqual(custom.modelChoice()?.currentValue, "m1")
    let actual = try HarnessTestSupport.awaitResult { try await custom.setModel("alias-m2") }
    XCTAssertEqual(actual, "m2")
    let sent = try HarnessTestSupport.readJSON(atPath: recordedConfigId)
    XCTAssertEqual(sent["configId"]?.stringValue, "custom-model-id")
  }

  /// 3 CLI の `sessionMeta`・自前 MCP ツール帰属判定・追加端末出力・`status`/`title` 省略の遅延 diff を検証する。
  func testCliSpecificToolOwnershipExtraOutputAndDelayedToolContent() throws {
    for kind in HarnessAgentKind.allCases {
      try assertCliDifferences(for: kind)
    }
  }

  private func assertCliDifferences(for kind: HarnessAgentKind) throws {
    let dumpPath = TestScratch.caseDir.appendingPathComponent("meta-\(kind.rawValue).json").path
    let updates = LockedBox<[HarnessACPSessionUpdate]>([])
    let permCalls = LockedBox<[HarnessACPToolCallInfo]>([])
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          kind: kind,
          arguments: ["--cli-style", kind.rawValue, "--dump-session", dumpPath]
        ),
        events: HarnessTestSupport.makeEvents(
          onUpdate: { u in updates.mutate { $0.append(u) } },
          onPermission: { req in
            permCalls.mutate { $0.append(req.toolCall) }
            return .selected(optionId: "allow")
          }
        )
      )
    }
    _ = try HarnessTestSupport.awaitResult {
      try await conn.prompt(
        "!mcp-permission orbeharness Skill\n!terminal-delta t1 run chunk1\n!delayed-diff a.txt old new"
      )
    }
    HarnessTestSupport.closeConnection(conn)

    let sessionMeta = try HarnessTestSupport.readJSON(atPath: dumpPath)["params"]?["_meta"]
    if kind == .claude {
      XCTAssertNotNil(sessionMeta?["claudeCode"]?["options"]?["disallowedTools"])
    } else {
      XCTAssertNil(sessionMeta)
    }

    let recorded = updates.get()
    let mcpToolCall = try XCTUnwrap(
      recorded.compactMap { update -> HarnessACPToolCallInfo? in
        guard case .toolCall(let info) = update, info.title == "Skill" else { return nil }
        return info
      }.first
    )
    let tools: Set<String> = ["Skill", "Agent", "AskParent", "AskUserQuestion"]
    XCTAssertTrue(kind.isToolOfServer(mcpToolCall, server: "orbeharness", exposedTools: tools))
    XCTAssertFalse(kind.isToolOfServer(mcpToolCall, server: "other", exposedTools: tools))
    if kind == .claude {
      let reqCall = try XCTUnwrap(permCalls.get().first)
      XCTAssertFalse(kind.isToolOfServer(reqCall, server: "orbeharness", exposedTools: tools))
    }
    let deltas = recorded.compactMap { update -> String? in
      guard case .toolCallUpdate(let info) = update else { return nil }
      return kind.extraOutput(from: info)
    }
    XCTAssertEqual(deltas, kind == .codex ? ["chunk1"] : [])

    let delayedDiff = recorded.compactMap { update -> HarnessACPToolCallUpdate? in
      guard case .toolCallUpdate(let info) = update,
        info.status == nil, info.title == nil,
        let content = info.content, !content.isEmpty
      else { return nil }
      return info
    }.first
    XCTAssertEqual(delayedDiff?.content, [.diff(path: "a.txt", oldText: "old", newText: "new")])
  }

  private func assertCapabilityRejected(_ item: CapabilityCase) throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("\(item.name).pid").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "\(item.name).py",
      body: """
        import json, os, sys
        tmp = \(pythonLiteral(pidFile)) + ".tmp"
        with open(tmp, "w") as f:
          f.write(str(os.getpid()))
        os.replace(tmp, \(pythonLiteral(pidFile)))
        payload = json.loads(\(pythonLiteral(item.resultJSON)))
        for line in sys.stdin:
          msg = json.loads(line)
          if msg.get("method") == "initialize":
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": payload}), flush=True)
          elif msg.get("method") == "session/new":
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": {"sessionId": "s1"}}), flush=True)
        """
    )
    let queue = DispatchQueue(label: "test.harness.cap.\(item.name)")
    let exited = LockedBox(false)
    do {
      _ = try HarnessTestSupport.awaitResult {
        try await HarnessACPConnection.start(
          HarnessTestSupport.makeOptions(
            executable: script,
            deliveryQueue: queue,
            timing: HarnessTestSupport.shortTiming
          ),
          events: HarnessTestSupport.makeEvents(onExit: { _ in exited.set(true) })
        )
      }
      XCTFail("\(item.name): 起動拒否されるはずが成功した")
    } catch let error as HarnessACPError {
      XCTAssertEqual(error, item.expected, "\(item.name): 期待エラーと不一致")
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    XCTAssertTrue(HarnessTestSupport.isProcessGone(pid), "\(item.name): 子プロセス回収済み")
    HarnessTestSupport.drainQueue(queue)
    XCTAssertFalse(
      exited.get(),
      "\(item.name): 起動失敗時は onExit 非発火（対: testDeliveryOrderAndReentrancyOnDeliveryQueue）"
    )
  }

  private func makeBothSystemPromptCapsScript(dumpPath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "both_caps.py",
      body: """
        import json, sys
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          if m == "initialize":
            res = {"protocolVersion": 1, "agentCapabilities": {
              "sessionCapabilities": {"resume": {}, "systemPrompt": {}},
              "_meta": {"antigravity": {"systemPrompt": {"append": True}}}
            }}
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": res}), flush=True)
          elif m == "session/new":
            with open(\(pythonLiteral(dumpPath)), "w") as f:
              json.dump(msg["params"], f)
            res = {"sessionId": "s1"}
            print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": res}), flush=True)
        """
    )
  }

  private func makeCustomConfigScript(recordPath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "custom_config.py",
      body: """
        import json, sys
        opts = [
          {"id": "thinking", "type": "boolean", "category": "model", "currentValue": True},
          {"id": "custom-model-id", "name": "Model", "type": "select", "category": "model",
           "currentValue": "m1", "options": [
             {"value": "m1", "name": "M1"}, {"value": "m2", "name": "M2"}]}
        ]
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          if m == "initialize":
            caps = {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
            send({"jsonrpc": "2.0", "id": msg["id"],
                  "result": {"protocolVersion": 1, "agentCapabilities": caps}})
          elif m == "session/new":
            upd = {"sessionId": "s1",
                   "update": {"sessionUpdate": "config_option_update", "configOptions": opts}}
            send({"jsonrpc": "2.0", "method": "session/update", "params": upd})
            send({"jsonrpc": "2.0", "id": msg["id"], "result": {"sessionId": "s1"}})
          elif m == "session/set_config_option":
            with open(\(pythonLiteral(recordPath)), "w") as f:
              json.dump(msg["params"], f)
            updated = [opts[0], dict(opts[1], currentValue="m2")]
            send({"jsonrpc": "2.0", "id": msg["id"], "result": {"configOptions": updated}})
        """
    )
  }
}
