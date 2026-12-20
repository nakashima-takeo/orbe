import Darwin
import Foundation

final class FakeACPServer {
  static let models = ["fake-small", "fake-large"]
  static let aliases = ["large": "fake-large"]

  let config: FakeACPConfig
  private let stateLock = NSLock()
  private let writeLock = NSLock()
  private var sessions: [String: FakeSession] = [:]
  private var nextClientRequestId = 1
  private var pendingResponses: [Int: (NSCondition, [String: Any]?)] = [:]
  let deferredQuotaRequests = FakeDeferredQuotaRequests()

  init(config: FakeACPConfig) {
    self.config = config
  }

  func send(_ object: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
    data.append(0x0A)
    writeLock.lock()
    defer { writeLock.unlock() }
    writeAllFD(STDOUT_FILENO, data)
  }

  func sendResult(id: Any, result: [String: Any]) {
    send(["jsonrpc": "2.0", "id": id, "result": result])
  }

  func sendError(id: Any, code: Int, message: String) {
    send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
  }

  func sendUpdate(sessionId: String, update: [String: Any]) {
    send([
      "jsonrpc": "2.0",
      "method": "session/update",
      "params": ["sessionId": sessionId, "update": update],
    ])
  }

  /// 応答を待つ。`onSent` は要求の送信直後に要求 ID を受け取る（`$/cancel_request` の送信に使う）。
  func sendClientRequest(
    method: String, params: [String: Any], onSent: ((Int) -> Void)? = nil
  ) -> [String: Any]? {
    let condition = NSCondition()
    stateLock.lock()
    let id = nextClientRequestId
    nextClientRequestId += 1
    pendingResponses[id] = (condition, nil)
    stateLock.unlock()

    send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    onSent?(id)

    condition.lock()
    while true {
      stateLock.lock()
      let response = pendingResponses[id]?.1
      stateLock.unlock()
      if let response {
        condition.unlock()
        stateLock.lock()
        pendingResponses.removeValue(forKey: id)
        stateLock.unlock()
        return response
      }
      condition.wait()
    }
  }

  func resolveModel(_ value: String) -> String? {
    let resolved = Self.aliases[value] ?? value
    return Self.models.contains(resolved) ? resolved : nil
  }

  func makeConfigOptions(currentModel: String, currentMode: String) -> [[String: Any]] {
    let flat = Self.models.map { ["value": $0, "name": $0] }
    let options: [[String: Any]]
    if config.groupedModels {
      options = [["group": "default", "name": "Default", "options": flat]]
    } else {
      options = flat
    }
    let modeOptions = config.cliStyle.modeOptions.map { ["value": $0, "name": $0] }
    return [
      [
        "id": "mode",
        "name": "Mode",
        "category": "mode",
        "type": "select",
        "currentValue": currentMode,
        "options": modeOptions,
      ],
      [
        "id": "model",
        "name": "Model",
        "category": "model",
        "type": "select",
        "currentValue": currentModel,
        "options": options,
      ],
    ]
  }

  func handleLine(_ data: Data) {
    guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return
    }
    guard let method = obj["method"] as? String else {
      handleClientResponse(obj)
      return
    }
    let id = obj["id"]
    let params = obj["params"] as? [String: Any] ?? [:]
    switch method {
    case "initialize":
      guard let id, !config.noConnect else { return }
      sendResult(id: id, result: buildInitializeResult())
    case "session/new":
      guard let id else { return }
      handleSessionOpen(id: id, method: method, params: params, resumed: false)
    case "session/resume":
      guard let id else { return }
      handleSessionOpen(id: id, method: method, params: params, resumed: true)
    case "session/set_config_option":
      guard let id else { return }
      handleSetConfigOption(id: id, params: params)
    case "session/prompt":
      guard let id else { return }
      handlePrompt(id: id, params: params)
    case "session/cancel":
      if let sessionId = params["sessionId"] as? String {
        session(for: sessionId)?.markCancelled()
      }
    case "quota/status":
      guard let id else { return }
      handleQuotaStatus(id: id)
    default:
      if let id { sendError(id: id, code: -32601, message: "method not found: \(method)") }
    }
  }

  private func handleClientResponse(_ obj: [String: Any]) {
    guard let id = obj["id"] as? Int else { return }
    stateLock.lock()
    guard let entry = pendingResponses[id] else {
      stateLock.unlock()
      return
    }
    let condition = entry.0
    pendingResponses[id] = (condition, obj)
    stateLock.unlock()
    condition.lock()
    condition.signal()
    condition.unlock()
  }

  private func buildInitializeResult() -> [String: Any] {
    var sessionCaps: [String: Any] = [:]
    if !config.noResume { sessionCaps["resume"] = [String: Any]() }
    var agentCaps: [String: Any] = [:]
    if !config.noSystemPrompt {
      switch config.systemPromptMode {
      case .standard:
        sessionCaps["systemPrompt"] = [String: Any]()
      case .antigravity:
        agentCaps["_meta"] = ["antigravity": ["systemPrompt": ["append": true]]]
      }
    }
    agentCaps["sessionCapabilities"] = sessionCaps
    if config.quotaJSON != nil || config.quotaErrorCode != nil {
      agentCaps["quota"] = [String: Any]()
    }
    if let raw = config.mcpCapabilitiesJSON,
      let capabilities = try? JSONSerialization.jsonObject(with: Data(raw.utf8))
    {
      agentCaps["mcpCapabilities"] = capabilities
    }
    return [
      "protocolVersion": 1,
      "agentCapabilities": agentCaps,
      "agentInfo": ["name": "fake-agent", "version": "0.1.0"],
    ]
  }

  private func handleSessionOpen(
    id: Any,
    method: String,
    params: [String: Any],
    resumed: Bool
  ) {
    if let path = config.dumpSessionPath {
      writeJSONFile(path: path, object: ["method": method, "params": params])
    }
    let sessionId: String
    if resumed {
      guard let requested = params["sessionId"] as? String, !requested.isEmpty else {
        sendError(id: id, code: -32602, message: "missing sessionId")
        return
      }
      sessionId = requested
    } else {
      sessionId = UUID().uuidString
    }
    let session = FakeSession(
      id: sessionId,
      resumed: resumed,
      params: params,
      initialModel: Self.models[0],
      initialMode: config.cliStyle.initialMode
    )
    stateLock.lock()
    sessions[sessionId] = session
    stateLock.unlock()

    var result: [String: Any] = [
      "configOptions": makeConfigOptions(currentModel: session.model, currentMode: session.mode)
    ]
    if !resumed { result["sessionId"] = sessionId }
    sendResult(id: id, result: result)
  }

  private func handleSetConfigOption(id: Any, params: [String: Any]) {
    guard let sessionId = params["sessionId"] as? String,
      let session = session(for: sessionId),
      let rawValue = params["value"] as? String
    else {
      let requested = params["value"].map { String(describing: $0) } ?? "nil"
      sendError(id: id, code: -32602, message: "invalid config option: \(requested)")
      return
    }
    let configId = params["configId"] as? String ?? "model"
    if configId == "mode" {
      guard config.cliStyle.modeOptions.contains(rawValue) else {
        sendError(id: id, code: -32602, message: "unknown mode: \(rawValue)")
        return
      }
      stateLock.lock()
      session.mode = rawValue
      let model = session.model
      stateLock.unlock()
      sendResult(
        id: id,
        result: ["configOptions": makeConfigOptions(currentModel: model, currentMode: rawValue)])
      return
    }
    guard let resolved = resolveModel(rawValue) else {
      sendError(id: id, code: -32602, message: "unknown model: \(rawValue)")
      return
    }
    guard resolved != config.rejectedModel else {
      sendError(id: id, code: -32603, message: "model switch rejected: \(resolved)")
      return
    }
    stateLock.lock()
    session.model = resolved
    let mode = session.mode
    stateLock.unlock()
    sendResult(
      id: id,
      result: ["configOptions": makeConfigOptions(currentModel: resolved, currentMode: mode)])
  }

  private func handlePrompt(id: Any, params: [String: Any]) {
    guard let sessionId = params["sessionId"] as? String,
      let session = session(for: sessionId)
    else {
      sendError(id: id, code: -32602, message: "unknown session")
      return
    }
    let blocks = params["prompt"] as? [[String: Any]] ?? []
    let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
      .joined()
    session.resetCancel()
    Thread.detachNewThread {
      switch runPromptScript(server: self, session: session, text: text) {
      case .stop(let stopReason):
        self.sendResult(id: id, result: ["stopReason": stopReason])
      case .error(let code, let message, let data):
        var error: [String: Any] = ["code": code, "message": message]
        if let data { error["data"] = data }
        self.send(["jsonrpc": "2.0", "id": id, "error": error])
      }
    }
  }

  func currentModel(of session: FakeSession) -> String {
    stateLock.lock()
    defer { stateLock.unlock() }
    return session.model
  }

  func currentMode(of session: FakeSession) -> String {
    stateLock.lock()
    defer { stateLock.unlock() }
    return session.mode
  }

  func setSessionModel(_ session: FakeSession, to model: String) {
    stateLock.lock()
    session.model = model
    stateLock.unlock()
  }

  private func session(for id: String) -> FakeSession? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return sessions[id]
  }
}

func writeAllFD(_ fd: Int32, _ data: Data) {
  data.withUnsafeBytes { raw in
    guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
    var sent = 0
    while sent < data.count {
      let n = Darwin.write(fd, base + sent, data.count - sent)
      if n > 0 {
        sent += n
      } else if n < 0, errno == EINTR {
        continue
      } else {
        break
      }
    }
  }
}

func writeJSONFile(path: String, object: Any) {
  guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  else {
    return
  }
  try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
}

private func spawnGrandchild(pidFile: String) {
  var actions: posix_spawn_file_actions_t?
  posix_spawn_file_actions_init(&actions)
  defer { posix_spawn_file_actions_destroy(&actions) }
  posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
  posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
  posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
  let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("60"), nil]
  defer { argv.forEach { free($0) } }
  var child: pid_t = 0
  if posix_spawn(&child, "/bin/sleep", &actions, nil, argv, environ) == 0 {
    try? "\(child)\n".write(toFile: pidFile, atomically: true, encoding: .utf8)
  }
}

private func runStdinLoop(server: FakeACPServer, exitOnEOF: Bool) {
  var buffer = Data()
  var chunk = [UInt8](repeating: 0, count: 16 * 1024)
  while true {
    let n = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
    if n > 0 {
      buffer.append(contentsOf: chunk[0..<n])
      while let nl = buffer.firstIndex(of: 0x0A) {
        let line = buffer.subdata(in: buffer.startIndex..<nl)
        buffer.removeSubrange(buffer.startIndex...nl)
        if !line.isEmpty { server.handleLine(line) }
      }
      continue
    }
    if n < 0, errno == EINTR { continue }
    if exitOnEOF { Darwin.exit(0) }
    while true { pause() }
  }
}

private func runFakeACP() {
  signal(SIGPIPE, SIG_IGN)
  let config = FakeACPConfig.parse(Array(CommandLine.arguments.dropFirst()))
  if config.ignoreSigterm {
    signal(SIGTERM, SIG_IGN)
    DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 60) {
      Darwin.exit(0)
    }
  }
  if let text = config.startupStderr {
    writeAllFD(STDERR_FILENO, Data(text.utf8))
  }
  if let envPath = config.dumpEnvPath {
    writeJSONFile(path: envPath, object: ProcessInfo.processInfo.environment)
  }
  if let pidFile = config.spawnGrandchildPidFile {
    spawnGrandchild(pidFile: pidFile)
  }
  if let code = config.exitCode {
    Darwin.exit(code)
  }
  let server = FakeACPServer(config: config)
  runStdinLoop(server: server, exitOnEOF: !config.ignoreSigterm)
}

runFakeACP()
