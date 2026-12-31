import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessACPConnectionTests {
  private struct CapabilityCase {
    let name: String
    let resultJSON: String
    let expected: HarnessACPError
  }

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
    let eager: HarnessJSONValue = .array([.string(HarnessMCPServer.serverName)])
    XCTAssertEqual(
      bothParams["_meta"],
      .object(["antigravity": .object(["eagerMcpServers": eager])])
    )
  }

  func testAgySessionMetaMergesEagerMcpServersAndSystemPromptInEveryOpening() throws {
    let eager: HarnessJSONValue = .array([.string(HarnessMCPServer.serverName)])
    let antigravityWithPrompt: HarnessJSONValue = .object([
      "eagerMcpServers": eager,
      "systemPrompt": .object(["append": .string("追加指示")]),
    ])
    let expectedWithPrompt: HarnessJSONValue = .object(["antigravity": antigravityWithPrompt])
    let expectedEmptyPrompt: HarnessJSONValue = .object([
      "antigravity": .object(["eagerMcpServers": eager])
    ])

    let (sessionId, newDump) = try startAgyAntigravitySession(
      dumpName: "agy-meta-new.json", systemPrompt: "追加指示", opening: .new)
    XCTAssertEqual(newDump["method"], .string("session/new"))
    XCTAssertEqual(newDump["params"]?["_meta"], expectedWithPrompt)
    XCTAssertNil(newDump["params"]?["systemPrompt"])

    let (_, resumeDump) = try startAgyAntigravitySession(
      dumpName: "agy-meta-resume.json", systemPrompt: "追加指示", opening: .resume(sessionId: sessionId)
    )
    XCTAssertEqual(resumeDump["method"], .string("session/resume"))
    XCTAssertEqual(resumeDump["params"]?["_meta"], expectedWithPrompt)
    XCTAssertNil(resumeDump["params"]?["systemPrompt"])

    let (_, forkDump) = try startAgyAntigravitySession(
      dumpName: "agy-meta-fork.json", systemPrompt: "追加指示",
      opening: .fork(.init(kind: .agy, sessionId: sessionId, id: "m1")))
    let fork: HarnessJSONValue = .object(["version": .int(1), "messageId": .string("m1")])
    XCTAssertEqual(forkDump["method"], .string("session/fork"))
    XCTAssertEqual(
      forkDump["params"]?["_meta"],
      .object([
        "antigravity": antigravityWithPrompt,
        "jetbrains": .object(["air": .object(["fork": fork])]),
      ]))
    XCTAssertNil(forkDump["params"]?["systemPrompt"])

    let (_, emptyDump) = try startAgyAntigravitySession(
      dumpName: "agy-meta-empty.json", systemPrompt: "", opening: .resume(sessionId: sessionId))
    XCTAssertEqual(emptyDump["method"], .string("session/resume"))
    XCTAssertEqual(emptyDump["params"]?["_meta"], expectedEmptyPrompt)
    XCTAssertNil(emptyDump["params"]?["systemPrompt"])
  }

  private func startAgyAntigravitySession(
    dumpName: String,
    systemPrompt: String,
    opening: HarnessSessionOpening
  ) throws -> (String, HarnessJSONValue) {
    let dumpPath = TestScratch.caseDir.appendingPathComponent(dumpName).path
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          kind: .agy,
          arguments: ["--system-prompt-mode", "antigravity", "--dump-session", dumpPath],
          systemPrompt: systemPrompt,
          opening: opening
        ),
        events: HarnessTestSupport.makeEvents()
      )
    }
    let sessionId = conn.sessionId
    HarnessTestSupport.closeConnection(conn)
    return (sessionId, try HarnessTestSupport.readJSON(atPath: dumpPath))
  }

  func testModelConfigOptionsDynamicResolutionAndCachePreservation() throws {
    let grouped = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(arguments: ["--grouped-models"], initialModel: "fake-large"),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(grouped) }
    XCTAssertEqual(
      grouped.info.initialModel, .applied(requested: "fake-large", actual: "fake-large"))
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
    assertExpectedSessionMeta(sessionMeta, for: kind)

    let recorded = updates.get()
    let mcpToolCall = try XCTUnwrap(
      recorded.compactMap { update -> HarnessACPToolCallInfo? in
        guard case .toolCall(let info) = update, info.title == "Skill" else { return nil }
        return info
      }.first
    )
    let tools: Set<String> = ["Skill", "Agent", "AskParent", "AskUserQuestion"]
    XCTAssertTrue(kind.isToolOfServer(mcpToolCall, server: "orbeharness", toolNames: tools))
    XCTAssertFalse(kind.isToolOfServer(mcpToolCall, server: "other", toolNames: tools))
    if kind == .claude {
      let reqCall = try XCTUnwrap(permCalls.get().first)
      XCTAssertFalse(kind.isToolOfServer(reqCall, server: "orbeharness", toolNames: tools))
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

  private func assertExpectedSessionMeta(_ meta: HarnessJSONValue?, for kind: HarnessAgentKind) {
    switch kind {
    case .claude:
      XCTAssertNotNil(meta?["claudeCode"]?["options"]?["disallowedTools"])
    case .codex:
      XCTAssertNil(meta)
    case .agy:
      let eager: HarnessJSONValue = .array([.string(HarnessMCPServer.serverName)])
      XCTAssertEqual(meta, .object(["antigravity": .object(["eagerMcpServers": eager])]))
    }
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

  func testAvailableCommandsReceivedBeforeEstablishmentAreKeptAndReplacedByUpdates() throws {
    let valid = #"{"name":"deploy","description":"本番へ\n反映する"}"#
    let invalid = [
      #"{"name":"","description":""}"#, #"{"name":"two words","description":""}"#,
      #"{"name":"bidi\u202e","description":""}"#, #"{"name":"zero\u200bwidth","description":""}"#,
      #"{"name":"\#(String(repeating: "a", count: 129))","description":""}"#,
      #"{"name":"no-description"}"#, "1",
    ]
    let updates = LockedBox<[HarnessACPSessionUpdate]>([])
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          arguments: ["--commands-json", "[\((invalid + [valid]).joined(separator: ","))]"],
          initialModel: "fake-large"),
        events: HarnessTestSupport.makeEvents(onUpdate: { update in
          updates.mutate { $0.append(update) }
        }))
    }
    defer { HarnessTestSupport.closeConnection(conn) }
    XCTAssertEqual(
      conn.latestAvailableCommands, [.init(name: "deploy", description: "本番へ 反映する")])
    XCTAssertEqual(updates.get(), [])

    _ = try HarnessTestSupport.awaitResult {
      try await conn.prompt(
        #"!commands-update [{"name":"$review","description":""}]"# + "\n!commands-update 1")
    }
    let replaced = [HarnessACPAvailableCommand(name: "$review", description: "")]
    XCTAssertEqual(conn.latestAvailableCommands, replaced)
    XCTAssertEqual(updates.get(), [.availableCommandsUpdate(replaced)])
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
