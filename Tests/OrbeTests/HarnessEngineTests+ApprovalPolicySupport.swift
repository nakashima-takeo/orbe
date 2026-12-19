import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 承認ポリシー実行エンジンテスト用の宣言的 Python ACP アダプタ生成と共通観測ヘルパ。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  struct ApprovalStubConfig: Encodable {
    var modes: [String] = ["default", "auto", "acceptEdits", "bypassPermissions"]
    var initialMode: String = "default"
    var rejectModes: [String] = []
    /// 指定モードの N 回目（1 始まり）の `set_config_option` のみ拒否する（ロールバック失敗用）。
    var rejectModeOnCall: [String: Int] = [:]
    /// 指定モード要求時に実モードを別値へサイレントクランプして返す（`valueMismatch` 用）。
    var clampModes: [String: String] = [:]
    /// 指定モード要求時に非配列 `configOptions` 応答を返す（`invalidResponse` 用）。
    var invalidResponseModes: [String] = []
    /// 指定モード要求時に `configOptions: []`（`mode` 項目欠落応答）を返す。
    var emptyOptionsModes: [String] = []
    var gateMode: String?
    var gateEnteredPath: String?
    var gateReleasePath: String?
    var crashOnGateMode: String?
    var gateConnectEnteredPath: String?
    var gateConnectReleasePath: String?
    var gateModelEnteredPath: String?
    var gateModelReleasePath: String?
    var pidPath: String?
    var termFlagPath: String?
    var allowExitPath: String?
    var modeLogPath: String?
    var promptLogPath: String?
    var permLogPath: String?
    var mcpLogPath: String?
  }

  func makeApprovalStubCommand(
    named name: String,
    config: ApprovalStubConfig
  ) throws -> HarnessAdapterCommand {
    let scriptPath = try HarnessTestSupport.makePythonScript(
      named: "approval_stub_\(name).py",
      body: Self.approvalStubPython
    )
    let configURL = TestScratch.caseDir.appendingPathComponent("approval_cfg_\(name).json")
    try JSONEncoder().encode(config).write(to: configURL)
    return HarnessAdapterCommand(
      executable: scriptPath,
      arguments: [configURL.path],
      environment: ["PATH": "/usr/bin:/bin"]
    )
  }

  func readLinesIfPresent(atPath path: String) -> [String] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
  }

  func touchFlag(atPath path: String) throws {
    let tmp = path + ".tmp"
    try Data("1".utf8).write(to: URL(fileURLWithPath: tmp))
    _ = rename(tmp, path)
  }

  func hasAutoApprovedEntry(in hub: HarnessHub, sessionId: String) -> Bool {
    hub.entries(forSession: sessionId).contains {
      if case .autoApproved = $0 { return true }
      return false
    }
  }

  func openHub(_ options: HarnessHubOptions) throws -> HarnessHub {
    try Support.awaitMain {
      let hub = try HarnessHub.makeNew(options)
      try await hub.startRootSession()
      return hub
    }
  }

  func queryFakeACPMode(in hub: HarnessHub, sessionId: String = "s1") throws -> String {
    for entry in hub.entries(forSession: sessionId).reversed() {
      guard case .message(let text) = entry else { continue }
      for candidate in [text, text.components(separatedBy: "tool ").first ?? ""] {
        if let obj = HarnessJSONValue.parse(line: Data(candidate.utf8))?.objectValue,
          let mode = obj["mode"]?.stringValue
        {
          return mode
        }
      }
    }
    XCTFail("session-info に mode が見つからない: \(Support.messages(in: hub, sessionId: sessionId))")
    return ""
  }

  private static let approvalStubPython = """
    import json, os, signal, socket, sys, threading, time
    \(HarnessTestSupport.signalSafeStdinReader)
    cfg = json.load(open(sys.argv[1]))
    lock = threading.Lock()
    state = {"mode": cfg["initialMode"], "model": "fake-small", "mode_calls": {}, "mcp_sock": None,
             "prompt_id": None, "perm_events": {}, "perm_results": {}, "cancel_ev": None}
    if cfg.get("pidPath"):
      with open(cfg["pidPath"] + ".tmp", "w") as f: f.write(str(os.getpid()))
      os.replace(cfg["pidPath"] + ".tmp", cfg["pidPath"])
    def send(obj):
      with lock: print(json.dumps(obj), flush=True)
    def write_flag(path):
      if not path: return
      with open(path + ".tmp", "w") as f: f.write("1")
      os.replace(path + ".tmp", path)
    def append_line(path, text):
      if not path: return
      with lock:
        with open(path, "a") as f: f.write(text + "\\n")
    def wait_flag(path):
      while path and not os.path.exists(path): time.sleep(0.005)
    def on_term(_sig, _frame):
      write_flag(cfg.get("termFlagPath"))
      wait_flag(cfg.get("allowExitPath"))
      os._exit(0)
    if cfg.get("termFlagPath") or cfg.get("allowExitPath"):
      signal.signal(signal.SIGTERM, on_term)
    def config_opts():
      return [
        {"id": "model", "name": "Model", "category": "model", "type": "select",
         "currentValue": state["model"],
         "options": [{"value": "fake-small", "name": "Small"}, {"value": "fake-large", "name": "Large"}]},
        {"id": "mode", "name": "Mode", "category": "mode", "type": "select",
         "currentValue": state["mode"],
         "options": [{"value": v, "name": v} for v in cfg["modes"]]},
      ]
    def call_mcp(tool, arguments):
      s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(10); s.connect(state["mcp_sock"])
      last = None
      for req in [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2024-11-05"}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": tool, "arguments": arguments}},
      ]:
        s.sendall((json.dumps(req) + "\\n").encode()); buf = b""
        while not buf.endswith(b"\\n"):
          c = s.recv(4096)
          if not c: break
          buf += c
        last = json.loads(buf.decode())
      s.close()
      is_err = bool(last and (last.get("error") or last.get("result", {}).get("isError")))
      append_line(cfg.get("mcpLogPath"), f"{tool}:{'error' if is_err else 'ok'}")
      return last
    def request_perm(req_id, title, kinds):
      ev = threading.Event()
      state["perm_events"][req_id] = ev
      opts = [{"optionId": f"opt_{i}_{k}", "name": k, "kind": k} for i, k in enumerate(kinds)]
      send({"jsonrpc": "2.0", "id": req_id, "method": "session/request_permission",
            "params": {"sessionId": "s", "toolCall": {"toolCallId": req_id, "title": title}, "options": opts}})
      ev.wait(15)
      res = state["perm_results"].get(req_id, "timeout")
      append_line(cfg.get("permLogPath"), f"{title}:{res}")
      return res
    def run_prompt(mid, text):
      append_line(cfg.get("promptLogPath"), state["mode"])
      cancel_ev = threading.Event()
      state["cancel_ev"] = cancel_ev
      stop = "end_turn"
      for raw_line in text.splitlines():
        line = raw_line.strip()
        if line.startswith("perm:"):
          _, title, kinds = line.split(":", 2)
          request_perm(f"p-{mid}-{title}", title, [k for k in kinds.split(",") if k])
        elif line.startswith("spawn:"):
          _, role, body = line.split(":", 2)
          call_mcp("Agent", {"role": role, "prompt": body.replace("|", "\\n").replace(";", "|")})
        elif line.startswith("resume:"):
          _, cid, body = line.split(":", 2)
          call_mcp("Agent", {"resume": cid, "prompt": body.replace("|", "\\n").replace(";", "|")})
        elif line.startswith("ask:"):
          q = line.split(":", 1)[1]
          call_mcp("AskUserQuestion", {"questions": [{"question": q, "header": "Q",
            "options": [{"label": "OK", "description": ""}], "multiSelect": False}]})
        elif line == "wait-cancel":
          cancel_ev.wait(15)
          if cancel_ev.is_set(): stop = "cancelled"
        elif line.startswith("wait-flag:"):
          wait_flag(line.split(":", 1)[1])
        elif line.startswith("signal-flag:"):
          write_flag(line.split(":", 1)[1])
        elif line == "quota-error":
          send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32003, "message": "quota exceeded"}})
          return
        elif line == "exit":
          os._exit(2)
        elif line == "info":
          send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "s",
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": json.dumps({"mode": state["mode"]})}}}})
      send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": stop}})
    def handle_set_config(mid, params):
      cid, val = params.get("configId"), params.get("value")
      if cid == "model":
        if cfg.get("gateModelEnteredPath"):
          write_flag(cfg["gateModelEnteredPath"]); wait_flag(cfg.get("gateModelReleasePath"))
        state["model"] = val
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": config_opts()}})
        return
      append_line(cfg.get("modeLogPath"), val)
      count = state["mode_calls"].get(val, 0) + 1
      state["mode_calls"][val] = count
      if cfg.get("crashOnGateMode") == val:
        os._exit(2)
      if cfg.get("gateMode") == val:
        write_flag(cfg.get("gateEnteredPath")); wait_flag(cfg.get("gateReleasePath"))
      if val in cfg.get("invalidResponseModes", []):
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": "not-an-array"}})
        return
      if val in cfg.get("emptyOptionsModes", []):
        send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": []}})
        return
      if val in cfg.get("rejectModes", []) or cfg.get("rejectModeOnCall", {}).get(val) == count:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32001, "message": f"rejected:{val}"}})
        return
      clamped = cfg.get("clampModes", {}).get(val)
      state["mode"] = clamped if clamped is not None else val
      send({"jsonrpc": "2.0", "id": mid, "result": {"configOptions": config_opts()}})
    for line in iter_stdin_lines():
      msg = json.loads(line)
      m, mid = msg.get("method"), msg.get("id")
      if m == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1,
          "agentCapabilities": {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}}})
      elif m in ("session/new", "session/resume"):
        servers = msg.get("params", {}).get("mcpServers", [])
        if servers: state["mcp_sock"] = servers[0]["args"][1]
        if cfg.get("gateConnectEnteredPath"):
          write_flag(cfg["gateConnectEnteredPath"]); wait_flag(cfg.get("gateConnectReleasePath"))
        sid = msg.get("params", {}).get("sessionId", "s-py")
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": sid, "configOptions": config_opts()}})
      elif m == "session/set_config_option":
        threading.Thread(target=handle_set_config, args=(mid, msg["params"]), daemon=True).start()
      elif m == "session/prompt":
        text = "".join(b.get("text", "") for b in msg["params"].get("prompt", []))
        threading.Thread(target=run_prompt, args=(mid, text), daemon=True).start()
      elif m == "session/cancel":
        if state["cancel_ev"]: state["cancel_ev"].set()
      elif mid in state["perm_events"] and "result" in msg:
        out = msg["result"].get("outcome", {})
        state["perm_results"][mid] = out.get("optionId") or out.get("outcome", "")
        state["perm_events"][mid].set()
    if cfg.get("allowExitPath"):
      write_flag(cfg.get("termFlagPath"))
      wait_flag(cfg.get("allowExitPath"))
      os._exit(0)
    """
}
