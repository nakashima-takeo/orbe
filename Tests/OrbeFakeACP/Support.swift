import Darwin
import Foundation

struct FakeACPConfig {
  enum SystemPromptMode: String {
    case standard
    case antigravity
  }

  enum CLIStyle: String {
    case claude
    case codex
    case agy

    var modeOptions: [String] {
      switch self {
      case .claude: ["default", "acceptEdits", "plan", "auto", "bypassPermissions"]
      case .codex: ["read-only", "workspace-write", "agent", "agent-full-access"]
      case .agy: ["default", "accept-edits", "auto", "plan"]
      }
    }

    var effortConfigId: String {
      switch self {
      case .claude: "effort"
      case .codex: "reasoning_effort"
      case .agy: "thought_level"
      }
    }

    var initialMode: String {
      switch self {
      case .claude, .agy: "default"
      case .codex: "agent"
      }
    }
  }

  var noConnect = false
  var noResume = false
  var noSystemPrompt = false
  var systemPromptMode: SystemPromptMode = .standard
  var models = ["fake-small", "fake-large"]
  var groupedModels = false
  var ignoreSigterm = false
  var spawnGrandchildPidFile: String?
  var dumpEnvPath: String?
  var dumpSessionPath: String?
  var dumpQuotaRequestsPath: String?
  var exitCode: Int32?
  var startupStderr: String?
  var cliStyle: CLIStyle = .claude
  var quotaJSON: String?
  var quotaHangs = false
  var quotaErrorCode: Int?
  var quotaDefers = false
  var rejectedModel: String?
  var mcpCapabilitiesJSON: String?
  var scriptsByMention: [String: String] = [:]
  var commandsJSON: String?
  var dumpPromptsPath: String?
  var dumpRequestsPath: String?
  var efforts: [String: FakeModelEfforts] = [:]
  var cliEffort: String?
  var defaultModelDescription: String?
  var rejectedEffort: String?
  var effortAppliedInstead: String?
  var optionsHang = false
  var modelGatePath: String?
  var configUpdatePath: String?
  var sendsInitialQuota = false
  var effortGatePath: String?
  var announcesModelSwitch = false
  var modelRejectedAfterSwitch: String?
  var modelAfterModeSwitch: String?
  var effortAfterModeSwitch: String?
  var newSessionId: String?
  var sendsContextPositions = false
  var rejectsFork = false
  var newSessionGatePath: String?
  var sessionMemory: SessionMemory?
  var supportsSteering = false

  static func parse(_ arguments: [String]) -> FakeACPConfig {
    var config = FakeACPConfig()
    var index = 0
    while index < arguments.count {
      let arg = arguments[index]
      let nextValue: () -> String? = {
        guard index + 1 < arguments.count else { return nil }
        index += 1
        return arguments[index]
      }
      switch arg {
      case "--no-connect": config.noConnect = true
      case "--no-resume": config.noResume = true
      case "--no-system-prompt": config.noSystemPrompt = true
      case "--system-prompt-mode":
        if let raw = nextValue(), let mode = SystemPromptMode(rawValue: raw) {
          config.systemPromptMode = mode
        }
      case "--default-model-description": config.defaultModelDescription = nextValue()
      case "--add-model":
        if let model = nextValue() { config.models.append(model) }
      case "--grouped-models": config.groupedModels = true
      case "--ignore-sigterm": config.ignoreSigterm = true
      case "--spawn-grandchild": config.spawnGrandchildPidFile = nextValue()
      case "--dump-env": config.dumpEnvPath = nextValue()
      case "--dump-session": config.dumpSessionPath = nextValue()
      case "--dump-quota-requests": config.dumpQuotaRequestsPath = nextValue()
      case "--exit-code":
        if let raw = nextValue(), let code = Int32(raw) { config.exitCode = code }
      case "--stderr": config.startupStderr = nextValue()
      case "--cli-style":
        if let raw = nextValue(), let style = CLIStyle(rawValue: raw) { config.cliStyle = style }
      case "--quota-json": config.quotaJSON = nextValue()
      case "--quota-hang": config.quotaHangs = true
      case "--quota-error":
        if let raw = nextValue(), let code = Int(raw) { config.quotaErrorCode = code }
      case "--quota-defer": config.quotaDefers = true
      case "--reject-model": config.rejectedModel = nextValue()
      case "--mcp-http": config.mcpCapabilitiesJSON = #"{"http":true}"#
      case "--mcp-capabilities-json": config.mcpCapabilitiesJSON = nextValue()
      case "--scripts-by-mention":
        if let path = nextValue(), let data = FileManager.default.contents(atPath: path) {
          config.scriptsByMention =
            (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
        }
      case "--commands-json": config.commandsJSON = nextValue()
      case "--dump-prompts": config.dumpPromptsPath = nextValue()
      case "--quota-file":
        if let path = nextValue() {
          config.quotaJSON = try? String(contentsOfFile: path, encoding: .utf8)
        }
      default:
        config.parseEffortArgument(arg, nextValue: nextValue)
      }
      index += 1
    }
    return config
  }

  private mutating func parseEffortArgument(_ arg: String, nextValue: () -> String?) {
    switch arg {
    case "--dump-requests": dumpRequestsPath = nextValue()
    case "--steering": supportsSteering = true
    case "--efforts-json":
      efforts =
        nextValue().flatMap {
          try? JSONDecoder().decode([String: FakeModelEfforts].self, from: Data($0.utf8))
        } ?? [:]
    case "--cli-effort": cliEffort = nextValue()
    case "--reject-effort": rejectedEffort = nextValue()
    case "--apply-effort-instead": effortAppliedInstead = nextValue()
    case "--options-hang": optionsHang = true
    case "--model-gate": modelGatePath = nextValue()
    case "--config-update-file": configUpdatePath = nextValue()
    case "--initial-quota": sendsInitialQuota = true
    case "--effort-gate": effortGatePath = nextValue()
    case "--announce-model-switch": announcesModelSwitch = true
    case "--reject-model-after-switch": modelRejectedAfterSwitch = nextValue()
    case "--model-after-mode-switch": modelAfterModeSwitch = nextValue()
    case "--effort-after-mode-switch": effortAfterModeSwitch = nextValue()
    case "--new-session-id": newSessionId = nextValue()
    case "--context-positions": sendsContextPositions = true
    case "--reject-fork": rejectsFork = true
    case "--new-session-gate": newSessionGatePath = nextValue()
    case "--session-memory": sessionMemory = nextValue().map(SessionMemory.init)
    default: break
    }
  }
}

func waitForFile(_ path: String) {
  while access(path, F_OK) != 0 { usleep(2_000) }
}

func writeJSONFile(path: String, object: Any) {
  guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  else {
    return
  }
  try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
}

func appendJSONLine(path: String, object: Any) {
  guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
  else { return }
  line.append(0x0A)
  let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
  guard fd >= 0 else { return }
  defer { close(fd) }
  writeAllFD(fd, line)
}

struct MCPServerConfig {
  let command: String
  let args: [String]
}

final class FakeSession {
  let id: String
  let resumed: Bool
  let cwd: String
  let systemPrompt: Any?
  let meta: Any?
  let mcpServers: [Any]
  let mcpServer: MCPServerConfig?
  var model: String
  var mode: String
  var effort: String?
  var isEffortExplicit = false
  var hasOutput = false
  var hasTurnOutput = false

  private let cancelCondition = NSCondition()
  private var cancelled = false
  private var runningPromptId: Any?
  private var steeredTexts: [String] = []

  init(
    id: String,
    resumed: Bool,
    params: [String: Any],
    initialModel: String,
    initialMode: String,
    initialEffort: String?
  ) {
    self.id = id
    self.resumed = resumed
    self.cwd = params["cwd"] as? String ?? ""
    self.systemPrompt = params["systemPrompt"]
    self.meta = params["_meta"]
    self.model = initialModel
    self.mode = initialMode
    self.effort = initialEffort
    self.mcpServers = params["mcpServers"] as? [Any] ?? []
    if let servers = params["mcpServers"] as? [[String: Any]],
      let harness = servers.first(where: { $0["name"] as? String == "orbeharness" }),
      let command = harness["command"] as? String
    {
      self.mcpServer = MCPServerConfig(command: command, args: harness["args"] as? [String] ?? [])
    } else {
      self.mcpServer = nil
    }
  }

  func beginTurn(promptId: Any) {
    hasTurnOutput = false
    cancelCondition.lock()
    defer { cancelCondition.unlock() }
    cancelled = false
    runningPromptId = promptId
    steeredTexts = []
  }

  func endTurn() -> Any? {
    cancelCondition.lock()
    defer { cancelCondition.unlock() }
    defer { runningPromptId = nil }
    return runningPromptId
  }

  var isRunningTurn: Bool {
    cancelCondition.lock()
    defer { cancelCondition.unlock() }
    return runningPromptId != nil
  }

  func steer(
    _ text: String, promptId: Any? = nil, isRead: Bool,
    respond: (_ previousPromptId: Any) -> Void
  ) -> Bool {
    cancelCondition.lock()
    defer { cancelCondition.unlock() }
    guard let current = runningPromptId else { return false }
    if let promptId { runningPromptId = promptId }
    respond(current)
    if isRead { steeredTexts.append(text) }
    cancelCondition.broadcast()
    return true
  }

  func waitForSteer() -> String? {
    cancelCondition.lock()
    defer { cancelCondition.unlock() }
    while steeredTexts.isEmpty, !cancelled { cancelCondition.wait() }
    return cancelled ? nil : steeredTexts.removeFirst()
  }

  func markCancelled() {
    cancelCondition.lock()
    cancelled = true
    cancelCondition.broadcast()
    cancelCondition.unlock()
  }

  func waitForCancel() {
    cancelCondition.lock()
    while !cancelled { cancelCondition.wait() }
    cancelCondition.unlock()
  }
}

func invokeMCP(
  config: MCPServerConfig,
  method: String,
  params: [String: Any]
) -> [String: Any]? {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: config.command)
  process.arguments = config.args
  let inPipe = Pipe()
  let outPipe = Pipe()
  process.standardInput = inPipe
  process.standardOutput = outPipe
  process.standardError = FileHandle.nullDevice
  do {
    try process.run()
  } catch {
    return ["error": ["message": "spawn failed: \(error.localizedDescription)"]]
  }

  let messages: [[String: Any]] = [
    [
      "jsonrpc": "2.0",
      "id": 1,
      "method": "initialize",
      "params": [
        "protocolVersion": "2025-06-18",
        "capabilities": [String: Any](),
        "clientInfo": ["name": "orbe-fake-acp", "version": "0.1.0"],
      ],
    ],
    ["jsonrpc": "2.0", "method": "notifications/initialized"],
    ["jsonrpc": "2.0", "id": 2, "method": method, "params": params],
  ]
  for message in messages {
    if var data = try? JSONSerialization.data(withJSONObject: message) {
      data.append(0x0A)
      inPipe.fileHandleForWriting.write(data)
    }
  }
  try? inPipe.fileHandleForWriting.close()

  let rawOutput = outPipe.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()

  for slice in rawOutput.split(separator: 0x0A) {
    if let obj = try? JSONSerialization.jsonObject(with: Data(slice)) as? [String: Any],
      obj["id"] as? Int == 2
    {
      return obj
    }
  }
  return nil
}
