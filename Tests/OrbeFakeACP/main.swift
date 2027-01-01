import Darwin
import Foundation

final class FakeACPServer {
  let config: FakeACPConfig
  let stateLock = NSLock()
  private let writeLock = NSLock()
  private var sessions: [String: FakeSession] = [:]
  private var nextClientRequestId = 1
  private var pendingResponses: [Int: (NSCondition, [String: Any]?)] = [:]
  private var handlingPermissions = 0
  let quotaState = FakeQuotaState()
  private(set) var clientDeclaresModelEfforts = false
  private(set) var clientDeclaresCursors = false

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
    switch update["sessionUpdate"] as? String {
    case "agent_message_chunk", "agent_thought_chunk", "tool_call", "tool_call_update":
      session(for: sessionId)?.hasOutput = true
      session(for: sessionId)?.hasTurnOutput = true
    default: break
    }
    send([
      "jsonrpc": "2.0",
      "method": "session/update",
      "params": ["sessionId": sessionId, "update": update],
    ])
  }

  var isHandlingPermission: Bool { stateLock.withLock { handlingPermissions > 0 } }

  func countHandlingPermissions(_ change: Int) {
    stateLock.withLock { handlingPermissions += change }
  }

  var hasUnansweredRequest: Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return pendingResponses.values.contains { $0.1 == nil }
  }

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
    recordRequest(method: method, params: params)
    switch method {
    case "initialize":
      clientDeclaresModelEfforts = Self.declaresModelEfforts(params)
      clientDeclaresCursors = Self.declaresCursors(params)
      guard let id, !config.noConnect else { return }
      sendResult(id: id, result: buildInitializeResult())
    case "session/new", "session/resume", "session/fork":
      guard let id else { return }
      afterGate(method == "session/resume" ? nil : config.newSessionGatePath) {
        self.handleSessionOpen(
          id: id, method: method, params: params, resumed: method == "session/resume")
      }
    case "session/options":
      guard let id else { return }
      handleSessionOptions(id: id, params: params)
    case "session/set_config_option":
      guard let id else { return }
      let gate = params["configId"] as? String == "model" ? config.modelGatePath : nil
      afterGate(gate) { self.handleSetConfigOption(id: id, params: params) }
    case "session/prompt", "_session/steering":
      guard let id else { return }
      handlePrompt(id: id, method: method, params: params)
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

  private func recordRequest(method: String, params: [String: Any]) {
    guard let path = config.dumpRequestsPath else { return }
    appendJSONLine(path: path, object: ["method": method, "params": params])
  }

  private static func declaresModelEfforts(_ params: [String: Any]) -> Bool {
    let capabilities = params["clientCapabilities"] as? [String: Any]
    let meta = capabilities?["_meta"] as? [String: Any]
    return (meta?["jetbrains"] as? [String: Any])?["air"] != nil
  }

  private static func declaresCursors(_ params: [String: Any]) -> Bool {
    let capabilities = params["clientCapabilities"] as? [String: Any]
    return (capabilities?["session"] as? [String: Any])?["cursors"] != nil
  }

  private func buildInitializeResult() -> [String: Any] {
    var sessionCaps: [String: Any] = [:]
    if supportsSessionOptions { sessionCaps["options"] = [String: Any]() }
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
    var result: [String: Any] = [
      "protocolVersion": 1,
      "agentCapabilities": agentCaps,
      "agentInfo": ["name": "fake-agent", "version": "0.1.0"],
    ]
    if config.supportsSteering { result["_meta"] = ["steering": ["supported": true]] }
    return result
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
    if method == "session/fork", config.rejectsFork {
      sendError(id: id, code: -32602, message: "fork rejected")
      return
    }
    let sessionId: String
    if resumed {
      guard let requested = params["sessionId"] as? String, !requested.isEmpty else {
        sendError(id: id, code: -32602, message: "missing sessionId")
        return
      }
      sessionId = requested
    } else {
      sessionId = config.newSessionId ?? UUID().uuidString
    }
    guard openMemory(of: sessionId, method: method, params: params) else {
      sendError(id: id, code: -32602, message: "unknown session or position")
      return
    }
    let session = FakeSession(
      id: sessionId,
      resumed: resumed,
      params: params,
      initialModel: config.models[0],
      initialMode: config.cliStyle.initialMode,
      initialEffort: effortOfCLISettings(for: config.models[0])
    )
    stateLock.lock()
    sessions[sessionId] = session
    stateLock.unlock()

    var result: [String: Any] = ["configOptions": makeConfigOptions(for: session)]
    if !resumed { result["sessionId"] = sessionId }
    if config.sendsInitialQuota {
      send(["jsonrpc": "2.0", "method": "quota/status_update", "params": quotaStatusBody()])
    }
    sendResult(id: id, result: result)
    if let json = config.commandsJSON { sendAvailableCommands(sessionId: sessionId, json: json) }
    if let path = config.configUpdatePath {
      afterGate(path) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let options = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return }
        self.sendUpdate(
          sessionId: sessionId,
          update: [
            "sessionUpdate": "config_option_update", "configOptions": options,
          ])
      }
    }
  }

  private func handlePrompt(id: Any, method: String, params: [String: Any]) {
    guard let sessionId = params["sessionId"] as? String,
      let session = session(for: sessionId)
    else {
      sendError(id: id, code: -32602, message: "unknown session")
      return
    }
    let blocks = params["prompt"] as? [[String: Any]] ?? []
    let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
      .joined()
    if method == "_session/steering" {
      handleSteering(id: id, session: session, text: text)
      return
    }
    if let path = config.dumpPromptsPath {
      appendJSONLine(path: path, object: ["text": text, "model": session.model])
    }
    if config.cliStyle == .agy, session.isRunningTurn {
      handleOverlappingPrompt(id: id, session: session, text: text)
      return
    }
    session.beginTurn(promptId: id)
    sendTurnStartPosition(of: session)
    config.sessionMemory?.hear(text, in: sessionId)
    Thread.detachNewThread {
      let ending = answerPrompt(server: self, session: session, text: text)
      let id = session.endTurn() ?? id
      switch ending {
      case .stop(let stopReason):
        self.sendTurnEndPosition(of: session)
        self.sendResult(id: id, result: ["stopReason": stopReason])
      case .error(let code, let message, let data):
        var error: [String: Any] = ["code": code, "message": message]
        if let data { error["data"] = data }
        self.send(["jsonrpc": "2.0", "id": id, "error": error])
      }
    }
  }

  func session(for id: String) -> FakeSession? {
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
