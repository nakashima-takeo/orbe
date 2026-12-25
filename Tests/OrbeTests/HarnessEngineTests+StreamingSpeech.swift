import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testApprovalPolicySwitchDuringStreamingKeepsSingleMessageInTranscriptAndDB() throws {
    let dir = TestScratch.caseDir
    let entered = dir.appendingPathComponent("stream-policy.in").path
    let release = dir.appendingPathComponent("stream-policy.go").path
    let cmd = try makeStreamingSpeechStub(named: "stream_policy")
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let convId = UUID().uuidString
    let hub = try openHub(
      Support.makeOptions(
        conversationId: convId, approvalPolicy: .ask, launcher: { _ in cmd }, store: store))
    defer {
      try? touchFlag(atPath: release)
      Support.shutdown(hub)
    }

    hub.submitHuman("say:前半、\nsignal:\(entered)\nwait:\(release)\nsay:後半。")
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: entered)
          && hub.pendingEntries(forSession: "s1") == [.message(text: "前半、")]
      },
      timeout: Support.timeout)

    let switched = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    XCTAssertEqual(switched, .switched(.never))
    XCTAssertEqual(hub.pendingEntries(forSession: "s1"), [.message(text: "前半、")])

    try touchFlag(atPath: release)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let entries = hub.entries(forSession: "s1")
    let messages = entries.compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(messages, ["前半、後半。"])
    let policyIndex = try XCTUnwrap(
      entries.firstIndex {
        if case .approvalPolicy(let item) = $0 { return item.result == .switched }
        return false
      })
    let messageIndex = try XCTUnwrap(entries.firstIndex(of: .message(text: "前半、後半。")))
    XCTAssertLessThan(policyIndex, messageIndex, "承認ポリシー記録は回答直前に置かれ回答を分断しない")
    XCTAssertEqual(try store.loadConversation(id: convId).sessions.first?.entries, entries)
  }

  func testPermissionBoundariesInHubKeepTrackedParallelSpeechAndFlushUntrackedSelfTool() throws {
    let provider = StubHarnessContextProvider()
    provider.skills["demo"] = HarnessSkillDefinition(
      name: "demo", directory: "/tmp", body: "body")
    let cmd = try makeStreamingSpeechStub(named: "stream_perm")
    let hub = try openHub(
      Support.makeOptions(
        approvalPolicy: .never, launcher: { _ in cmd }, contextProvider: provider))
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      "tool-start:t1:Bash\nsay:前半\nperm:t1:Bash\ntool-done:t1\nsay:後半\n"
        + "perm-self:p-skill:Skill\nskill:demo\nsay:スキル後")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let entries = hub.entries(forSession: "s1")
    let bodyTypes = entries.drop(while: {
      if case .delivered = $0 { return false }
      return true
    }).dropFirst().map(\.entryType)
    XCTAssertEqual(
      bodyTypes,
      ["auto-approved", "tool", "message", "auto-approved", "skill-accepted", "message", "outcome"])
    let messages = entries.compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(messages, ["前半後半", "スキル後"])
  }

  private func makeStreamingSpeechStub(named name: String) throws -> HarnessAdapterCommand {
    let scriptPath = try HarnessTestSupport.makePythonScript(
      named: "streaming_speech_\(name).py",
      body: Self.streamingSpeechStubPython
    )
    return HarnessAdapterCommand(
      executable: scriptPath, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
  }

  private static let streamingSpeechStubPython = """
    import json, os, socket, sys, threading, time
    \(HarnessTestSupport.signalSafeStdinReader)
    lock = threading.Lock()
    state = {"mode": "default", "mcp_sock": None, "perm_events": {}}
    def send(obj):
      with lock: print(json.dumps(obj), flush=True)
    def update(payload):
      send({"jsonrpc": "2.0", "method": "session/update",
            "params": {"sessionId": "s", "update": payload}})
    def write_flag(path):
      with open(path + ".tmp", "w") as f: f.write("1")
      os.replace(path + ".tmp", path)
    def wait_flag(path):
      while not os.path.exists(path): time.sleep(0.005)
    def call_mcp(tool, arguments):
      s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(10); s.connect(state["mcp_sock"])
      for req in [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05"}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": tool, "arguments": arguments}},
      ]:
        s.sendall((json.dumps(req) + "\\n").encode()); buf = b""
        while not buf.endswith(b"\\n"):
          c = s.recv(4096)
          if not c: break
          buf += c
      s.close()
    def request_perm(req_id, tool_call):
      ev = threading.Event()
      state["perm_events"][req_id] = ev
      opts = [{"optionId": "allow_once", "name": "Allow", "kind": "allow_once"}]
      send({"jsonrpc": "2.0", "id": req_id, "method": "session/request_permission",
            "params": {"sessionId": "s", "toolCall": tool_call, "options": opts}})
      ev.wait(15)
    def run_prompt(mid, text):
      for raw in text.splitlines():
        line = raw.strip()
        if line.startswith("say:"):
          update({"sessionUpdate": "agent_message_chunk",
                  "content": {"type": "text", "text": line[4:]}})
        elif line.startswith("signal:"):
          write_flag(line[7:])
        elif line.startswith("wait:"):
          wait_flag(line[5:])
        elif line.startswith("tool-start:"):
          _, tid, title = line.split(":", 2)
          update({"sessionUpdate": "tool_call", "toolCallId": tid, "title": title,
                  "kind": "execute", "status": "in_progress"})
        elif line.startswith("tool-done:"):
          tid = line.split(":", 1)[1]
          update({"sessionUpdate": "tool_call_update", "toolCallId": tid, "status": "completed"})
        elif line.startswith("perm:"):
          _, tid, title = line.split(":", 2)
          request_perm(f"p-{mid}-{tid}", {"toolCallId": tid, "title": title})
        elif line.startswith("perm-self:"):
          _, tid, tool = line.split(":", 2)
          request_perm(f"p-{mid}-{tid}", {
            "toolCallId": tid, "title": tool,
            "_meta": {"claudeCode": {"toolName": f"mcp__orbeharness__{tool}"}}})
        elif line.startswith("skill:"):
          call_mcp("Skill", {"skill": line.split(":", 1)[1]})
      send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
    def config_opts():
      return [
        {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
         "currentValue": state["mode"],
         "options": [{"value": v, "name": v} for v in ["default", "auto", "acceptEdits", "bypassPermissions"]]},
      ]
    for line in iter_stdin_lines():
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1,
          "agentCapabilities": {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}}})
      elif m in ("session/new", "session/resume"):
        servers = msg.get("params", {}).get("mcpServers", [])
        if servers: state["mcp_sock"] = servers[0]["args"][1]
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "s-py", "configOptions": config_opts()}})
      elif m == "session/set_config_option":
        state["mode"] = msg["params"]["value"]
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": config_opts()}})
      elif m == "session/prompt":
        text = "".join(b.get("text", "") for b in msg["params"].get("prompt", []))
        threading.Thread(target=run_prompt, args=(mid, text), daemon=True).start()
      elif mid in state["perm_events"] and "result" in msg:
        state["perm_events"][mid].set()
    """
}
