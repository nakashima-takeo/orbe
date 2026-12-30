import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessMCPServerTests: OrbeTestCase {
  private struct ToolFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  private struct ValidationCase {
    let label: String
    let params: String
    let isProtocolError: Bool
  }

  func testEndToEndToolsListAndCallThroughFakeAcpAndRelay() throws {
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(
        skill: { "loaded:\($0.skill):\($0.args ?? "")" },
        agent: { "spawned:\($0.prompt):\($0.group ?? "")" },
        askParent: { _ in throw ToolFailure(message: "親からは呼べません") },
        askUser: { "asked:\($0.questions[0].header):\($0.questions[0].multiSelect)" }
      ),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }
    XCTAssertEqual(server.mcpServerSpec.name, "orbeharness")
    guard case .stdio(_, let args, let env) = server.mcpServerSpec.transport else {
      return XCTFail("orbeharness は stdio で接続する")
    }
    XCTAssertEqual(args, ["--relay", server.socketPath])
    XCTAssertEqual(env, [])

    try assertDirectWireListAndIsError(socketPath: server.socketPath)

    let messages = LockedBox<[String]>([])
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(mcpServers: [server.mcpServerSpec]),
        events: HarnessTestSupport.makeEvents(onUpdate: { update in
          if case .agentMessageChunk(let text) = update { messages.mutate { $0.append(text) } }
        })
      )
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    let askUserJSON =
      #"{"questions":[{"question":"q","header":"h","#
      + #""options":[{"label":"a","description":"d"}],"multiSelect":true}]}"#
    let prompt = [
      "!tool-list",
      #"!tool Skill {"skill":"plan","args":"x"}"#,
      #"!tool Agent {"prompt":"go","group":"g1"}"#,
      #"!tool AskParent {"question":"why"}"#,
      "!tool AskUserQuestion \(askUserJSON)",
    ].joined(separator: "\n")
    let stop = try HarnessTestSupport.awaitResult { try await conn.prompt(prompt) }
    XCTAssertEqual(stop, .endTurn)
    XCTAssertEqual(
      messages.get(),
      [
        "tools: Skill,Agent,ListModels,AskParent,AskUserQuestion",
        "tool Skill ok: loaded:plan:x",
        "tool Agent ok: spawned:go:g1",
        "tool AskParent error: 親からは呼べません",
        "tool AskUserQuestion ok: asked:h:true",
      ])
  }

  func testChildExposureAlwaysHasSkillAndOmitsAgentWithoutSpawn() throws {
    let cases: [(hasAgent: Bool, expected: [String])] = [
      (false, ["Skill", "AskParent", "AskUserQuestion"]),
      (true, ["Skill", "Agent", "ListModels", "AskParent", "AskUserQuestion"]),
    ]
    for combo in cases {
      var agentTools: (HarnessToolExposure.AgentHandler, HarnessToolExposure.ListModelsHandler)?
      if combo.hasAgent {
        agentTools = ({ "a:\($0.prompt)" }, { _ in "models" })
      }
      let exposure = HarnessToolExposure.child(
        skill: { "s:\($0.skill)" },
        agent: agentTools,
        askParent: { "p:\($0.question)" },
        askUser: { "u:\($0.questions.count)" }
      )
      let server = try HarnessMCPServer(
        exposure: exposure,
        relayBinaryPath: HarnessTestSupport.orbeMcpPath
      )
      defer { server.close() }
      let client = try RawUnixSocketClient(path: server.socketPath)
      defer { client.close() }

      try client.sendLine(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#)
      let tools = try XCTUnwrap(try client.readJSON()?["result"]?["tools"]?.arrayValue)
      XCTAssertEqual(tools.compactMap { $0["name"]?.stringValue }, combo.expected)

      try sendToolCall(client, id: .int(2), name: "Skill", argsJSON: #"{"skill":"x"}"#)
      XCTAssertEqual(firstText(try client.readJSON()), "s:x")
      if !combo.hasAgent {
        try sendToolCall(client, id: .int(3), name: "Agent", argsJSON: #"{"prompt":"x"}"#)
        XCTAssertEqual(try client.readJSON()?["error"]?["code"]?.intValue, -32602)
        try sendToolCall(client, id: .int(5), name: "ListModels", argsJSON: "{}")
        XCTAssertEqual(try client.readJSON()?["error"]?["code"]?.intValue, -32602)
      }
      try sendToolCall(client, id: .int(4), name: "AskParent", argsJSON: #"{"question":"ok"}"#)
      XCTAssertEqual(firstText(try client.readJSON()), "p:ok")
    }
  }

  func testToolCallValidationRejectsSchemaViolationsAndTypeConfusion() throws {
    let calls = LockedBox(0)
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(
        skill: { _ in
          calls.mutate { $0 += 1 }
          return "ok"
        },
        agent: { _ in
          calls.mutate { $0 += 1 }
          return "ok"
        },
        listModels: { _ in
          calls.mutate { $0 += 1 }
          return "ok"
        },
        askParent: { _ in
          calls.mutate { $0 += 1 }
          return "ok"
        },
        askUser: { input in
          calls.mutate { $0 += 1 }
          return "opts:\(input.questions[0].options.count)"
        }
      ),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }
    let client = try RawUnixSocketClient(path: server.socketPath)
    defer { client.close() }

    for (index, item) in Self.validationCases.enumerated() {
      let line =
        #"{"jsonrpc":"2.0","id":\#(index + 1),"method":"tools/call","params":\#(item.params)}"#
      try client.sendLine(line)
      let res = try XCTUnwrap(try client.readJSON(), "\(item.label): 応答なし")
      if item.isProtocolError {
        XCTAssertEqual(res["error"]?["code"]?.intValue, -32602, "\(item.label): -32602")
      } else {
        XCTAssertNil(res["error"], "\(item.label): ツールエラーを期待")
        XCTAssertEqual(res["result"]?["isError"], .bool(true), "\(item.label): isError: true")
      }
    }
    XCTAssertEqual(calls.get(), 0, "検証失敗時はハンドラを実行しない")

    let validArgs =
      #"{"questions":[{"question":"q","header":"h","options":[],"multiSelect":false}]}"#
    try sendToolCall(client, id: .int(99), name: "AskUserQuestion", argsJSON: validArgs)
    XCTAssertEqual(firstText(try client.readJSON()), "opts:0")
    XCTAssertEqual(calls.get(), 1)
  }

  func testConcurrentToolCallsAndCancellationProducesNoResponse() throws {
    let slowGate = AsyncGate()
    let cancelNormalGate = AsyncGate()
    let cancelThrowGate = AsyncGate()
    let normalDone = LockedBox(false)
    let throwDone = LockedBox(false)
    let selfCancelDone = LockedBox(false)
    let server = try HarnessMCPServer(
      exposure: HarnessTestSupport.makeRootExposure(skill: { input in
        switch input.skill {
        case "slow":
          _ = await slowGate.wait()
          return "slow-done"
        case "cancel-normal":
          defer { normalDone.set(true) }
          _ = await cancelNormalGate.wait(resumeOnCancel: false)
          return "should-be-dropped"
        case "cancel-throw":
          defer { throwDone.set(true) }
          _ = await cancelThrowGate.wait(resumeOnCancel: true)
          throw CancellationError()
        case "self-cancel":
          defer { selfCancelDone.set(true) }
          throw CancellationError()
        default:
          return "fast-done"
        }
      }),
      relayBinaryPath: HarnessTestSupport.orbeMcpPath
    )
    defer { server.close() }
    let client = try RawUnixSocketClient(path: server.socketPath)
    defer { client.close() }

    try sendToolCall(client, id: .int(1), name: "Skill", argsJSON: #"{"skill":"slow"}"#)
    pumpMain(until: { slowGate.hasEntered })
    try sendToolCall(client, id: .int(2), name: "Skill", argsJSON: #"{"skill":"fast"}"#)
    XCTAssertEqual(try client.readJSON()?["id"], .int(2), "後続の高速呼び出しが先に返る")
    slowGate.release()
    XCTAssertEqual(try client.readJSON()?["id"], .int(1))

    try sendToolCall(
      client, id: .string("c1"), name: "Skill", argsJSON: #"{"skill":"cancel-normal"}"#)
    try sendToolCall(
      client, id: .string("c2"), name: "Skill", argsJSON: #"{"skill":"cancel-throw"}"#)
    try sendToolCall(
      client, id: .string("c3"), name: "Skill", argsJSON: #"{"skill":"self-cancel"}"#)
    pumpMain(until: { cancelNormalGate.hasEntered && cancelThrowGate.hasEntered })
    try sendCancel(client, requestId: "c1")
    try sendCancel(client, requestId: "c2")
    pumpMain(until: { cancelNormalGate.wasCancelled && cancelThrowGate.wasCancelled })
    cancelNormalGate.release()
    pumpMain(
      until: { normalDone.get() && throwDone.get() && selfCancelDone.get() },
      "取消・CancellationError ハンドラがすべて脱出する")
    XCTAssertTrue(
      holds(for: 0.15) { !client.hasReadableData() },
      "取消済み・CancellationError 呼び出しから応答が送出されない")

    try client.sendLine(#"{"jsonrpc":"2.0","id":99,"method":"ping","params":{}}"#)
    XCTAssertEqual(try client.readJSON()?["id"], .int(99), "後続 ping のみが返る")
  }
}

extension HarnessMCPServerTests {
  private static let validationCases: [ValidationCase] = [
    .init(label: "params_not_object", params: #""str""#, isProtocolError: true),
    .init(
      label: "name_not_string", params: #"{"name":123,"arguments":{}}"#, isProtocolError: true),
    .init(
      label: "unknown_tool", params: #"{"name":"Unknown","arguments":{}}"#, isProtocolError: true),
    .init(
      label: "unknown_tool_before_args_check",
      params: #"{"name":"Unknown","arguments":"str"}"#, isProtocolError: true),
    .init(
      label: "args_not_object", params: #"{"name":"Skill","arguments":"str"}"#,
      isProtocolError: false),
    .init(
      label: "missing_required", params: #"{"name":"Skill","arguments":{}}"#, isProtocolError: false
    ),
    .init(
      label: "unknown_key", params: #"{"name":"Skill","arguments":{"skill":"a","extra":"b"}}"#,
      isProtocolError: false),
    .init(
      label: "null_optional", params: #"{"name":"Skill","arguments":{"skill":"a","args":null}}"#,
      isProtocolError: false),
    .init(
      label: "unknown_agent_role",
      params: #"{"name":"Agent","arguments":{"prompt":"go","role":"worker"}}"#,
      isProtocolError: false),
    .init(
      label: "empty_group", params: #"{"name":"Agent","arguments":{"prompt":"go","group":""}}"#,
      isProtocolError: false),
    .init(
      label: "empty_questions", params: #"{"name":"AskUserQuestion","arguments":{"questions":[]}}"#,
      isProtocolError: false),
    .init(
      label: "int_as_multiselect",
      params: #"{"name":"AskUserQuestion","arguments":{"questions":["#
        + #"{"question":"q","header":"h","options":[],"multiSelect":1}]}}"#,
      isProtocolError: false
    ),
    .init(
      label: "option_unknown_key",
      params: #"{"name":"AskUserQuestion","arguments":{"questions":["#
        + #"{"question":"q","header":"h","options":[{"label":"l","description":"d","x":1}],"#
        + #""multiSelect":false}]}}"#,
      isProtocolError: false
    ),
    .init(
      label: "list_models_unknown_key",
      params: #"{"name":"ListModels","arguments":{"cli":"codex","model":"x"}}"#,
      isProtocolError: false),
    .init(
      label: "list_models_unknown_cli",
      params: #"{"name":"ListModels","arguments":{"cli":"gemini"}}"#,
      isProtocolError: false),
    .init(
      label: "int_as_refresh", params: #"{"name":"ListModels","arguments":{"refresh":1}}"#,
      isProtocolError: false),
  ]

  private func assertDirectWireListAndIsError(socketPath: String) throws {
    let client = try RawUnixSocketClient(path: socketPath)
    defer { client.close() }
    try client.sendLine(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}"#)
    let listRes = try XCTUnwrap(try client.readJSON())
    let listed = try XCTUnwrap(listRes["result"]?["tools"]?.arrayValue)
    XCTAssertEqual(
      listed.compactMap { $0["name"]?.stringValue },
      ["Skill", "Agent", "ListModels", "AskParent", "AskUserQuestion"]
    )
    XCTAssertTrue(listed.allSatisfy { $0["annotations"] == nil }, "annotations は付けない")
    let agent = try XCTUnwrap(listed.first { $0["name"] == .string("Agent") })
    let properties = try XCTUnwrap(agent["inputSchema"]?["properties"]?.objectValue)
    XCTAssertEqual(properties["agent"]?["type"], .string("string"))
    XCTAssertNil(properties["role"])
    try sendToolCall(client, id: .int(2), name: "AskParent", argsJSON: #"{"question":"why"}"#)
    let errRes = try XCTUnwrap(try client.readJSON())
    XCTAssertNil(errRes["error"], "業務エラーは JSON-RPC error にしない")
    XCTAssertEqual(errRes["result"]?["isError"], .bool(true))
    XCTAssertEqual(firstText(errRes), "親からは呼べません")
    try sendToolCall(client, id: .int(3), name: "Skill", argsJSON: #"{"skill":"p","args":"a"}"#)
    let okRes = try XCTUnwrap(try client.readJSON())
    XCTAssertNil(okRes["error"])
    XCTAssertNil(okRes["result"]?["isError"])
    XCTAssertEqual(firstText(okRes), "loaded:p:a")
  }

  func sendToolCall(
    _ client: RawUnixSocketClient,
    id: HarnessJSONRPCID,
    name: String,
    argsJSON: String
  ) throws {
    let idToken: String =
      switch id {
      case .int(let n): "\(n)"
      case .string(let s): "\"\(s)\""
      }
    let line =
      #"{"jsonrpc":"2.0","id":\#(idToken),"method":"tools/call","#
      + #""params":{"name":"\#(name)","arguments":\#(argsJSON)}}"#
    try client.sendLine(line)
  }

  func sendCancel(_ client: RawUnixSocketClient, requestId: String) throws {
    let line =
      #"{"jsonrpc":"2.0","method":"notifications/cancelled","#
      + #""params":{"requestId":"\#(requestId)"}}"#
    try client.sendLine(line)
  }

  func firstText(_ response: HarnessJSONValue?) -> String? {
    response?["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue
  }
}
