import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessMCPServer` の 4 ツール公開境界・厳密入力検証・並行実行と取消・half-close drain・
/// 即時切断・ソケット制約（104B/`0600`/`0700`）・サイズ上限を実ソケットおよび実 `orbe-mcp --relay` 越しに守る。
///
/// 壊れると何が起きるか: 子セッションへ未許可の `Skill`/`Agent` が露出する、型混同入力が業務層へ漏れる、
/// 取消済み呼び出しに遅延応答してプロトコルが崩れる、ワンショット中継で `stdin` EOF と同時に応答が失われる、
/// またはソケット・一時ディレクトリが残留する。
final class HarnessMCPServerTests: OrbeTestCase {
  private struct ToolFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
  }

  private struct ExposureCase {
    let hasSkill: Bool
    let hasAgent: Bool
    let expected: [String]
  }

  private struct ValidationCase {
    let label: String
    let params: String
    let isProtocolError: Bool
  }

  /// `HarnessACPConnection` → 実 `orbe-fake-acp` → 実 `orbe-mcp --relay` → 実 `HarnessMCPServer` の導通。
  /// 親 `.root` は 4 ツール（`annotations` なし・`serverName == "orbeharness"`）を公開し、業務エラーは `isError: true` になる。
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
    XCTAssertEqual(server.mcpServerSpec.args, ["--relay", server.socketPath])
    XCTAssertEqual(server.mcpServerSpec.env, [])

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

  /// 子セッション `.child` は未許可の `Skill` / `Agent`（`Agent` 不許可時は `ListModels` も）を `tools/list` から除外し、
  /// 直接呼び出しも `-32602` で拒否する。
  func testChildExposureOmitsUnpermittedSkillAndAgent() throws {
    let cases = [
      ExposureCase(hasSkill: false, hasAgent: false, expected: ["AskParent", "AskUserQuestion"]),
      ExposureCase(
        hasSkill: true, hasAgent: false, expected: ["Skill", "AskParent", "AskUserQuestion"]
      ),
      ExposureCase(
        hasSkill: false, hasAgent: true,
        expected: ["Agent", "ListModels", "AskParent", "AskUserQuestion"]
      ),
    ]
    for combo in cases {
      var agentTools: (HarnessToolExposure.AgentHandler, HarnessToolExposure.ListModelsHandler)?
      if combo.hasAgent {
        agentTools = ({ "a:\($0.prompt)" }, { _ in "models" })
      }
      let exposure = HarnessToolExposure.child(
        skill: combo.hasSkill ? { "s:\($0.skill)" } : nil,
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

      if !combo.hasSkill {
        try sendToolCall(client, id: .int(2), name: "Skill", argsJSON: #"{"skill":"x"}"#)
        XCTAssertEqual(try client.readJSON()?["error"]?["code"]?.intValue, -32602)
      }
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

  /// 未登録ツールは `-32602`、登録済みツールの引数スキーマ違反・`Bool`/数値混同は `isError: true` で拒否しハンドラを呼ばない。空 `options` は受理する。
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

  /// 並行 `tools/call` が完了順に返り、`notifications/cancelled` とハンドラからの
  /// `CancellationError` 送出のいずれも無応答にする。
  /// 前提: `defer` でハンドラ脱出を待った後の `self.queue.async` 投入には外部観測口が無いため、
  /// `client.hasReadableData()` を `holds(for:)` で見張ってから `ping` 応答を確認する（配送経路変更時に要再確認）。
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
