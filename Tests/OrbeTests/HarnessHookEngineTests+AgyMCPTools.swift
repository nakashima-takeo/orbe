import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessHookEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testAgyCallMCPToolAutoApprovesSelfToolsSkipsHooksAndGatesOrbeControl() throws {
    let dumpPath = TestScratch.caseDir.appendingPathComponent("agy-session-new.json").path
    let permLogPath = TestScratch.caseDir.appendingPathComponent("perm-hook.jsonl").path
    let script = try makeAgyCallMCPToolScript(dumpPath: dumpPath)

    let provider = StubHarnessContextProvider()
    provider.systemPromptPrefix = "指示本文"
    let permHook = try permissionHook(
      "record-delegate",
      """
      cat >> '\(permLogPath)'
      printf '\\n' >> '\(permLogPath)'
      echo '{"decision":"delegate"}'
      """
    )
    provider.hookSource = .fixed(try recordingHooks([.postToolUse]) + [permHook])

    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .agy,
          approvalPolicy: .ask,
          launcher: { _ in
            HarnessAdapterCommand(
              executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          contextProvider: provider
        ))
    }
    hub.hookRunner = HarnessHookRunner()
    defer { Support.shutdown(hub) }

    let sessionMeta = try HarnessTestSupport.readJSON(atPath: dumpPath)["params"]?["_meta"]
    let antigravity = sessionMeta?["antigravity"]
    XCTAssertEqual(
      antigravity?["eagerMcpServers"],
      .array([.string(HarnessMCPServer.serverName)])
    )
    XCTAssertEqual(
      antigravity?["systemPrompt"]?["append"]?.stringValue?.hasPrefix("指示本文"),
      true
    )

    hub.submitHuman("run")
    let controlInquiry = try Support.waitForPermission(
      in: hub, title: "MCP Tool list_tabs", sessionId: "s1")
    try hub.answer(inquiryId: controlInquiry.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: 1)

    awaitRecorded(count: 1, "orbecontrol の 1 件だけ PostToolUse が発火する")
    try assertAgyCallMCPToolOutcomes(hub: hub, permLogPath: permLogPath)
  }

  private func assertAgyCallMCPToolOutcomes(hub: HarnessHub, permLogPath: String) throws {
    let entries = hub.entries(forSession: "s1")
    XCTAssertTrue(entries.contains(.autoApproved(title: "MCP Tool Skill")))
    XCTAssertTrue(entries.contains(.autoApproved(title: "MCP Tool ListModels")))
    XCTAssertTrue(entries.contains(.autoApproved(title: "Agent")))
    XCTAssertFalse(entries.contains(.autoApproved(title: "MCP Tool list_tabs")))

    let tools = entries.compactMap { entry -> HarnessToolEntry? in
      if case .tool(let tool) = entry { return tool }
      return nil
    }
    XCTAssertEqual(tools.map(\.title), ["MCP Tool ListModels", "MCP Tool list_tabs"])
    XCTAssertEqual(tools.map(\.kind), ["execute", "execute"])
    XCTAssertEqual(tools.map(\.status), [.completed, .completed])

    let postTool = try XCTUnwrap(recorded(.postToolUse).first)
    XCTAssertEqual(postTool["tool_use_id"], .string("ctrl1"))
    XCTAssertEqual(postTool["tool_name"], .string("call_mcp_tool"))
    XCTAssertEqual(postTool["tool_input"]?["ServerName"], .string("orbecontrol"))
    XCTAssertEqual(postTool["tool_input"]?["ToolName"], .string("list_tabs"))

    let permLines = try String(contentsOfFile: permLogPath, encoding: .utf8)
      .split(separator: "\n")
      .compactMap { HarnessJSONValue.parse(line: Data($0.utf8))?.objectValue }
    XCTAssertEqual(permLines.count, 1, "自前ツールでは PermissionRequest フックを起動しない")
    XCTAssertEqual(permLines.first?["tool_use_id"], .string("ctrl1"))
    XCTAssertEqual(permLines.first?["tool_name"], .string("call_mcp_tool"))
    XCTAssertEqual(permLines.first?["tool_input"]?["ServerName"], .string("orbecontrol"))
    XCTAssertEqual(
      Support.messages(in: hub, sessionId: "s1"),
      "skill=allow list=allow eager=allow ctrl=allow"
    )
  }

  private func makeAgyCallMCPToolScript(dumpPath: String) throws -> String {
    let escapedDump =
      dumpPath
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    return try HarnessTestSupport.makePythonScript(
      named: "agy_call_mcp_tool.py",
      body: Self.agyCallMCPToolScriptBody(dumpPath: escapedDump)
    )
  }

  private static let agyCallMCPToolStepsPython = """
    def mcp_input(server, tool):
      return {"ServerName": server, "ToolName": tool, "Arguments": {}}

    steps = [
      ("skill", "sk1",
        {"title": "MCP Tool Skill", "name": "call_mcp_tool", "kind": "execute"},
        {"title": "", "name": "", "kind": "", "status": "",
          "rawInput": mcp_input("orbeharness", "Skill")}),
      ("list", "lm1",
        {"title": "MCP Tool ListModels", "name": "call_mcp_tool", "kind": "execute",
          "rawInput": mcp_input("orbeharness", "ListModels")},
        {"title": "MCP Tool ListModels", "name": "call_mcp_tool", "kind": "execute", "status": "",
          "rawInput": mcp_input("orbeharness", "ListModels")}),
      ("eager", "eg1",
        {"title": "Agent", "name": "mcp_orbeharness_Agent", "kind": "other"},
        {"title": "Agent", "name": "mcp_orbeharness_Agent", "kind": "", "status": ""}),
      ("ctrl", "ctrl1",
        {"title": "MCP Tool list_tabs", "name": "call_mcp_tool", "kind": "execute",
          "rawInput": mcp_input("orbecontrol", "list_tabs")},
        {"title": "MCP Tool list_tabs", "name": "call_mcp_tool", "kind": "execute", "status": "",
          "rawInput": mcp_input("orbecontrol", "list_tabs")}),
    ]
    """

  private static func agyCallMCPToolScriptBody(dumpPath: String) -> String {
    """
    import json, sys

    def send(obj):
      print(json.dumps(obj), flush=True)

    def upd(u):
      send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s1", "update": u}})

    def ask(rid, call):
      send({"jsonrpc": "2.0", "id": rid, "method": "session/request_permission", "params": {
        "sessionId": "s1", "toolCall": call,
        "options": [
          {"optionId": "allow", "name": "Allow", "kind": "allow_once"},
          {"optionId": "reject", "name": "Reject", "kind": "reject_once"}
        ]
      }})

    \(agyCallMCPToolStepsPython)
    prompt_id, idx, outcomes = None, 0, {}

    def start_step(i):
      key, tid, call_extra, perm_extra = steps[i]
      upd({"sessionUpdate": "tool_call", "toolCallId": tid, "status": "in_progress", **call_extra})
      ask(f"p_{key}", {"toolCallId": tid, **perm_extra})

    for line in sys.stdin:
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
          "protocolVersion": 1,
          "agentCapabilities": {
            "sessionCapabilities": {"resume": {}},
            "_meta": {"antigravity": {"systemPrompt": {"append": True}}}
          }
        }})
      elif m == "session/new":
        with open("\(dumpPath)", "w") as f:
          json.dump({"method": m, "params": msg["params"]}, f)
        mo = \(HarnessTestSupport.defaultModeConfigOptionPython)
        mo["currentValue"] = "default"
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s1", "configOptions": [mo]}})
      elif m == "session/prompt":
        prompt_id, idx = mid, 0
        start_step(0)
      elif isinstance(mid, str) and mid.startswith("p_") and "result" in msg:
        key, tid, _, _ = steps[idx]
        outcomes[key] = msg["result"]["outcome"]["optionId"]
        upd({"sessionUpdate": "tool_call_update", "toolCallId": tid,
          "title": "", "name": "", "kind": "", "status": "completed"})
        idx += 1
        if idx < len(steps):
          start_step(idx)
        else:
          text = " ".join(f"{k}={outcomes[k]}" for k, _, _, _ in steps)
          upd({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}})
          send({"jsonrpc": "2.0", "id": prompt_id, "result": {"stopReason": "end_turn"}})
    """
  }
}
