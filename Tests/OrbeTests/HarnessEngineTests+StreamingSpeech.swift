import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  func testApprovalPolicySwitchAndPermissionDrainDuringStreamingPreserveSingleSpeechInDB() throws {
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

    hub.submitHuman(
      "tool-start:t1:Bash\nperm-bg:t1:Bash\nsay:前半、\nsignal:\(entered)\nwait:\(release)\n"
        + "wait-perm:t1\ntool-done:t1\nsay:後半。")
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: entered)
          && hub.inquiries.count == 1
          && hub.pendingEntries(forSession: "s1").last == .message(text: "前半、")
      },
      timeout: Support.timeout)

    let switched = try Support.awaitMain { await hub.setApprovalPolicy(.never) }
    XCTAssertEqual(switched, .switched(.never))
    XCTAssertTrue(hub.inquiries.isEmpty, "Allow all 昇格で滞留許可を一括解消する")
    XCTAssertEqual(
      hub.pendingEntries(forSession: "s1").last, .message(text: "前半、"),
      "ポリシー切替と一括自動許可のバッチでも進行中発話を閉じない")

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
    let autoIndex = try XCTUnwrap(entries.firstIndex(of: .autoApproved(title: "Bash")))
    let toolIndex = try XCTUnwrap(
      entries.firstIndex {
        if case .tool(let tool) = $0 { return tool.id == "t1" && tool.status == .completed }
        return false
      })
    let messageIndex = try XCTUnwrap(entries.firstIndex(of: .message(text: "前半、後半。")))
    XCTAssertLessThan(policyIndex, messageIndex)
    XCTAssertLessThan(autoIndex, messageIndex)
    XCTAssertLessThan(toolIndex, messageIndex)

    Support.shutdown(hub)
    store.close()
    try assertReopenedEntriesMatch(conversationId: convId, expected: entries)
  }

  func testPermissionBoundariesInHubKeepTrackedParallelSpeechAndFlushUntrackedToolsInDB() throws {
    let provider = StubHarnessContextProvider()
    provider.skills["demo"] = HarnessSkillDefinition(
      name: "demo", directory: "/tmp", body: "body")
    let cmd = try makeStreamingSpeechStub(named: "stream_perm")
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let convId = UUID().uuidString
    let hub = try openHub(
      Support.makeOptions(
        conversationId: convId, approvalPolicy: .never, launcher: { _ in cmd },
        contextProvider: provider, store: store))
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      "tool-start:t1:Bash\nsay:前半\nperm:t1:Bash\ntool-done:t1\nsay:後半\n"
        + "perm-self:p-skill:Skill\nskill:demo\nsay:スキル後\nperm:u1:Read\nsay:最後")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let entries = hub.entries(forSession: "s1")
    let bodyTypes = entries.drop(while: {
      if case .delivered = $0 { return false }
      return true
    }).dropFirst().map(\.entryType)
    XCTAssertEqual(
      bodyTypes,
      [
        "auto-approved", "tool", "message", "auto-approved", "skill-accepted",
        "message", "auto-approved", "message", "outcome",
      ])
    let messages = entries.compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(messages, ["前半後半", "スキル後", "最後"])

    Support.shutdown(hub)
    store.close()
    try assertReopenedEntriesMatch(conversationId: convId, expected: entries)
  }

  func testTrackedPermissionRequestSkipsEmptyDatabaseWriteAndPreservesUpdatedAt() throws {
    let dir = TestScratch.caseDir
    let ready = dir.appendingPathComponent("perm-noop.ready").path
    let sendPerm = dir.appendingPathComponent("perm-noop.send").path
    let cmd = try makeStreamingSpeechStub(named: "stream_perm_noop")
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let convId = UUID().uuidString
    let hub = try openHub(
      Support.makeOptions(
        conversationId: convId, approvalPolicy: .ask, launcher: { _ in cmd }, store: store))
    defer {
      try? touchFlag(atPath: sendPerm)
      Support.shutdown(hub)
    }

    hub.submitHuman(
      "tool-start:t1:Bash\nsay:前半\nsignal:\(ready)\nwait:\(sendPerm)\n"
        + "perm-bg:t1:Bash\nwait-perm:t1\ntool-done:t1\nsay:後半")
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: ready)
          && hub.pendingEntries(forSession: "s1").last == .message(text: "前半")
      },
      timeout: Support.timeout)

    let beforeUpdatedAt = hub.updatedAt
    let beforeEntryCount = hub.entries(forSession: "s1").count
    XCTAssertEqual(try store.loadConversation(id: convId).updatedAt, beforeUpdatedAt)
    XCTAssertTrue(
      sleepUntil(Support.timeout) {
        HarnessConversationPersistence.storedInstant(Date()) > beforeUpdatedAt
      })

    try touchFlag(atPath: sendPerm)
    pumpMain(until: { hub.inquiries.count == 1 }, timeout: Support.timeout)

    XCTAssertEqual(hub.updatedAt, beforeUpdatedAt)
    XCTAssertEqual(try store.loadConversation(id: convId).updatedAt, beforeUpdatedAt)
    XCTAssertEqual(hub.entries(forSession: "s1").count, beforeEntryCount)
    XCTAssertEqual(hub.pendingEntries(forSession: "s1").last, .message(text: "前半"))

    let inquiry = try XCTUnwrap(hub.inquiries.first)
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow_once"))
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let messages = hub.entries(forSession: "s1").compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(messages, ["前半後半"])
    XCTAssertGreaterThan(hub.updatedAt, beforeUpdatedAt)
    XCTAssertGreaterThan(try store.loadConversation(id: convId).updatedAt, beforeUpdatedAt)
  }

  func testForcedShutdownDuringParallelToolAndStreamingPersistsToolBeforeSpeechInDB() throws {
    let dir = TestScratch.caseDir
    let entered = dir.appendingPathComponent("stream-shutdown.in").path
    let release = dir.appendingPathComponent("stream-shutdown.go").path
    let cmd = try makeStreamingSpeechStub(named: "stream_shutdown")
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

    hub.submitHuman("tool-start:t1:Bash\nsay:途中回答\nsignal:\(entered)\nwait:\(release)")
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: entered)
          && hub.pendingEntries(forSession: "s1").count == 2
          && hub.pendingEntries(forSession: "s1").last == .message(text: "途中回答")
      },
      timeout: Support.timeout)

    Support.shutdown(hub)
    store.close()

    let reopened = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopened.close() }
    let saved = try reopened.loadConversation(id: convId)
    let savedEntries = try XCTUnwrap(saved.sessions.first?.entries)
    let body = Array(
      savedEntries.drop(while: {
        if case .delivered = $0 { return false }
        return true
      }).dropFirst())
    XCTAssertEqual(body.count, 3)
    guard case .tool(let closed) = body[0] else {
      return XCTFail("強制終了の永続履歴でも実行中ツールを進行中発話より先に確定する")
    }
    XCTAssertEqual(closed.id, "t1")
    XCTAssertEqual(closed.status, .unknown)
    XCTAssertEqual(body[1], .message(text: "途中回答"))
    XCTAssertEqual(body[2], .cancelled(cause: .exit, waits: []))
    XCTAssertEqual(HarnessHandoffContext.finalResponse(of: savedEntries), "途中回答")
  }

  private func assertReopenedEntriesMatch(
    conversationId: String, expected: [HarnessEntry]
  ) throws {
    let reopened = HarnessConversationStore.open(pruneOnOpen: false)
    defer { reopened.close() }
    let saved = try reopened.loadConversation(id: conversationId)
    XCTAssertEqual(saved.sessions.first?.entries, expected)
    let resumed = try HarnessHub.makeResumed(saved: saved, options: Support.makeResumeOptions())
    XCTAssertEqual(resumed.entries(forSession: "s1"), expected)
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
    state = {"mode": "default", "mcp_sock": None, "perm_events": {}, "perm_bg": {}}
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
        elif line.startswith("perm-bg:"):
          _, tid, title = line.split(":", 2)
          done = threading.Event()
          state["perm_bg"][tid] = done
          def run_bg(req_id=f"p-bg-{mid}-{tid}", tc={"toolCallId": tid, "title": title}, d=done):
            request_perm(req_id, tc)
            d.set()
          threading.Thread(target=run_bg, daemon=True).start()
        elif line.startswith("wait-perm:"):
          tid = line.split(":", 1)[1]
          state["perm_bg"][tid].wait(15)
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
