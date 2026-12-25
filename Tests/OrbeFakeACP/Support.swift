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
  var groupedModels = false
  var ignoreSigterm = false
  var spawnGrandchildPidFile: String?
  var dumpEnvPath: String?
  var dumpSessionPath: String?
  var exitCode: Int32?
  var startupStderr: String?
  var cliStyle: CLIStyle = .claude
  /// `quota/status` の応答本体（JSON 文字列）。指定時は `agentCapabilities.quota` を広告する。
  var quotaJSON: String?
  /// `quota/status` に応答しない（取消・時間切れの検証用）。
  var quotaHangs = false
  /// `quota/status` へこのコードの JSON-RPC エラーで応答する。指定時は `agentCapabilities.quota` を広告する。
  var quotaErrorCode: Int?
  /// `quota/status` への応答を `!quota-release` まで保留し、受信を `quota/status_update` 通知で知らせる（遅延応答の検証用）。
  var quotaDefers = false
  /// このモデルへの切替（`session/set_config_option`）を JSON-RPC エラーで拒否する（切替失敗の検証用）。
  var rejectedModel: String?
  /// `agentCapabilities.mcpCapabilities` として広告するオブジェクト（JSON 文字列）。未指定なら広告しない。
  var mcpCapabilitiesJSON: String?
  var scriptsByMention: [String: String] = [:]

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
      case "--grouped-models": config.groupedModels = true
      case "--ignore-sigterm": config.ignoreSigterm = true
      case "--spawn-grandchild": config.spawnGrandchildPidFile = nextValue()
      case "--dump-env": config.dumpEnvPath = nextValue()
      case "--dump-session": config.dumpSessionPath = nextValue()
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
      case "--quota-file":
        if let path = nextValue() {
          config.quotaJSON = try? String(contentsOfFile: path, encoding: .utf8)
        }
      default:
        break
      }
      index += 1
    }
    return config
  }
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
  /// 受信した `mcpServers` 配列そのもの（`!session-info` で返す）。
  let mcpServers: [Any]
  /// Orbe の `orbeharness` サーバー（ツール呼び出しの中継先）。
  let mcpServer: MCPServerConfig?
  var model: String
  var mode: String

  private let cancelCondition = NSCondition()
  private var cancelled = false

  init(
    id: String,
    resumed: Bool,
    params: [String: Any],
    initialModel: String,
    initialMode: String
  ) {
    self.id = id
    self.resumed = resumed
    self.cwd = params["cwd"] as? String ?? ""
    self.systemPrompt = params["systemPrompt"]
    self.meta = params["_meta"]
    self.model = initialModel
    self.mode = initialMode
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

  func resetCancel() {
    cancelCondition.lock()
    cancelled = false
    cancelCondition.unlock()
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
