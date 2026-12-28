import Darwin
import Foundation

enum HarnessSystemPromptDelivery: Equatable, Sendable {
  case standard
  case antigravityMeta
}

enum HarnessACPInitialModelMode: Equatable, Sendable {
  case required
  case fallbackToCurrent
}

enum HarnessACPInitialModelFallbackReason: Equatable, Sendable {
  case optionUnavailable
  case notInOptions
  case rejected(String)
}

enum HarnessACPInitialModelOutcome: Equatable, Sendable {
  case applied(requested: String, actual: String)
  case fallback(requested: String, actual: String?, reason: HarnessACPInitialModelFallbackReason)
}

enum HarnessACPModeFallbackReason: Equatable, Sendable {
  case notInOptions
  case rejected(String)
  case valueMismatch(actual: String?)
}

enum HarnessACPModeApplyOutcome: Equatable, Sendable {
  case applied(requested: String, actual: String)
  case fallback(requested: String, actual: String, reason: HarnessACPModeFallbackReason)
}

struct HarnessACPApprovalModeFallback: Equatable, Sendable {
  let policy: HarnessApprovalPolicy
  let preferredModes: [String]
}

struct HarnessACPApprovalPolicyDowngrade: Equatable, Sendable {
  let policy: HarnessApprovalPolicy
  let requestedMode: String?
  let appliedMode: String
  let detail: String?
}

struct HarnessACPConnectionInfo: Equatable, Sendable {
  let name: String
  let version: String
  let systemPromptDelivery: HarnessSystemPromptDelivery
  let initialModel: HarnessACPInitialModelOutcome?
  let initialApprovalMode: HarnessACPModeApplyOutcome?
  let approvalPolicyDowngrade: HarnessACPApprovalPolicyDowngrade?
  let desiredEffort: String?
  let supportsQuota: Bool
  let excludedHTTPMCPServers: [String]

  func effectiveModel(choice: HarnessModelChoice?, fallback: String? = nil) -> String? {
    switch initialModel {
    case .applied(_, let actual): actual
    case .fallback(_, let actual, _): actual
    case nil: choice?.currentValue ?? fallback
    }
  }

  init(
    name: String,
    version: String,
    systemPromptDelivery: HarnessSystemPromptDelivery,
    initialModel: HarnessACPInitialModelOutcome?,
    initialApprovalMode: HarnessACPModeApplyOutcome?,
    approvalPolicyDowngrade: HarnessACPApprovalPolicyDowngrade?,
    desiredEffort: String? = nil,
    supportsQuota: Bool = false,
    excludedHTTPMCPServers: [String] = []
  ) {
    self.name = name
    self.version = version
    self.systemPromptDelivery = systemPromptDelivery
    self.initialModel = initialModel
    self.initialApprovalMode = initialApprovalMode
    self.approvalPolicyDowngrade = approvalPolicyDowngrade
    self.desiredEffort = desiredEffort
    self.supportsQuota = supportsQuota
    self.excludedHTTPMCPServers = excludedHTTPMCPServers
  }
}

struct HarnessProcessRecorder {
  let environment: [String: String]
  let record: @Sendable (pid_t) -> ProcessGroupRecord
  let save: @MainActor (pid_t) throws -> Void
}

struct HarnessACPStartOptions {
  let kind: HarnessAgentKind
  let executable: String
  let arguments: [String]
  let cwd: String
  let environment: [String: String]?
  let addedEnvironment: [String: String]
  let systemPrompt: String
  let mcpServers: [HarnessACPMCPServer]
  let initialModel: String?
  let initialModelMode: HarnessACPInitialModelMode
  let effortRule: HarnessEffortRule
  let preferredApprovalModes: [String]
  let fallbackApprovalModes: [HarnessACPApprovalModeFallback]
  let resumeSessionId: String?
  let deliveryQueue: DispatchQueue?
  let timing: HarnessProcess.Timing
  let processRecorder: HarnessProcessRecorder?

  init(
    kind: HarnessAgentKind,
    executable: String,
    arguments: [String] = [],
    cwd: String,
    environment: [String: String]? = nil,
    addedEnvironment: [String: String] = [:],
    systemPrompt: String = "",
    mcpServers: [HarnessACPMCPServer] = [],
    initialModel: String? = nil,
    initialModelMode: HarnessACPInitialModelMode = .required,
    effortRule: HarnessEffortRule = .init(scene: .newSession(nil), policy: .init()),
    preferredApprovalModes: [String] = [],
    fallbackApprovalModes: [HarnessACPApprovalModeFallback] = [],
    resumeSessionId: String? = nil,
    deliveryQueue: DispatchQueue? = nil,
    timing: HarnessProcess.Timing = .default,
    processRecorder: HarnessProcessRecorder? = nil
  ) {
    self.kind = kind
    self.executable = executable
    self.arguments = arguments
    self.cwd = cwd
    self.environment = environment
    self.addedEnvironment = addedEnvironment
    self.systemPrompt = systemPrompt
    self.mcpServers = mcpServers
    self.initialModel = initialModel
    self.initialModelMode = initialModelMode
    self.effortRule = effortRule
    self.preferredApprovalModes = preferredApprovalModes
    self.fallbackApprovalModes = fallbackApprovalModes
    self.resumeSessionId = resumeSessionId
    self.deliveryQueue = deliveryQueue
    self.timing = timing
    self.processRecorder = processRecorder
  }
}

struct HarnessACPEvents {
  let onUpdate: (HarnessACPSessionUpdate) -> Void
  let onPermission: (HarnessACPPermissionRequest) async -> HarnessACPPermissionOutcome
  let onExit: (HarnessACPExitReason) -> Void
  let onQuotaStatusUpdate: (HarnessACPQuotaStatus) -> Void
}

enum HarnessACPStopReason: String, Equatable, Sendable {
  case endTurn = "end_turn"
  case maxTokens = "max_tokens"
  case maxTurnRequests = "max_turn_requests"
  case refusal = "refusal"
  case cancelled = "cancelled"
}

enum HarnessACPToolStatus: Equatable, Sendable {
  case pending
  case inProgress
  case completed
  case failed
  case unknown(String)

  init(acpValue: String) {
    switch acpValue {
    case "pending": self = .pending
    case "in_progress": self = .inProgress
    case "completed": self = .completed
    case "failed": self = .failed
    default: self = .unknown(acpValue)
    }
  }
}

enum HarnessACPToolContent: Equatable, Sendable {
  case text(String)
  case diff(path: String, oldText: String?, newText: String)
}

struct HarnessACPToolCallInfo: Equatable, Sendable {
  let toolCallId: String
  let title: String?
  let name: String?
  let kind: String?
  let status: HarnessACPToolStatus?
  let content: [HarnessACPToolContent]?
  let rawInput: HarnessJSONValue?
  let rawOutput: HarnessJSONValue?
  let meta: [String: HarnessJSONValue]?

  init(
    toolCallId: String,
    title: String?,
    name: String?,
    kind: String?,
    status: HarnessACPToolStatus?,
    content: [HarnessACPToolContent]?,
    rawInput: HarnessJSONValue?,
    rawOutput: HarnessJSONValue? = nil,
    meta: [String: HarnessJSONValue]?
  ) {
    self.toolCallId = toolCallId
    self.title = title
    self.name = name
    self.kind = kind
    self.status = status
    self.content = content
    self.rawInput = rawInput
    self.rawOutput = rawOutput
    self.meta = meta
  }
}

typealias HarnessACPToolCallUpdate = HarnessACPToolCallInfo

struct HarnessACPSelectOption: Codable, Equatable, Sendable {
  let value: String
  let name: String
  let description: String?

  init(value: String, name: String, description: String? = nil) {
    self.value = value
    self.name = name
    self.description = description
  }
}

struct HarnessACPConfigOption: Equatable, Sendable {
  let id: String
  let name: String
  let category: String?
  let currentValue: String
  let options: [HarnessACPSelectOption]
}

struct HarnessModelChoice: Equatable, Sendable {
  let configId: String
  let currentValue: String
  let options: [HarnessACPSelectOption]

  var isAuthoritative: Bool {
    HarnessIdentifier.isValidModelName(currentValue) && !options.isEmpty
  }

  func applying(_ actual: String, response: HarnessModelChoice?) -> Self {
    let received = response?.options ?? []
    return Self(
      configId: configId, currentValue: actual, options: received.isEmpty ? options : received)
  }
}

struct HarnessACPAvailableCommand: Codable, Equatable, Sendable {
  let name: String
  let description: String
}

enum HarnessACPSessionUpdate: Equatable, Sendable {
  case agentMessageChunk(String)
  case agentThoughtChunk(String)
  case toolCall(HarnessACPToolCallInfo)
  case toolCallUpdate(HarnessACPToolCallUpdate)
  case configOptionUpdate([HarnessACPConfigOption])
  case availableCommandsUpdate([HarnessACPAvailableCommand])
  case usageUpdate(HarnessACPUsageUpdate)
}

enum HarnessACPPermissionOptionKind: Equatable, Sendable {
  case allowOnce
  case allowAlways
  case rejectOnce
  case rejectAlways
  case unknown(String)

  init(acpValue: String) {
    switch acpValue {
    case "allow_once": self = .allowOnce
    case "allow_always": self = .allowAlways
    case "reject_once": self = .rejectOnce
    case "reject_always": self = .rejectAlways
    default: self = .unknown(acpValue)
    }
  }
}

struct HarnessACPPermissionOption: Equatable, Sendable {
  let optionId: String
  let name: String
  let kind: HarnessACPPermissionOptionKind
}

struct HarnessACPPermissionRequest: Equatable, Sendable {
  let sessionId: String
  let toolCall: HarnessACPToolCallInfo
  let options: [HarnessACPPermissionOption]
  let meta: [String: HarnessJSONValue]?
}

enum HarnessACPPermissionOutcome: Equatable, Sendable {
  case selected(optionId: String)
  case cancelled

  var jsonValue: HarnessJSONValue {
    switch self {
    case .selected(let optionId):
      return .object([
        "outcome": .object([
          "outcome": .string("selected"),
          "optionId": .string(optionId),
        ])
      ])
    case .cancelled:
      return .object([
        "outcome": .object([
          "outcome": .string("cancelled")
        ])
      ])
    }
  }
}

struct HarnessACPExitReason: Equatable, Sendable, CustomStringConvertible {
  let cause: HarnessProcess.TerminationCause?
  let exitCode: Int32?
  let signal: Int32?
  let stderrTail: String

  var description: String {
    var parts: [String] = []
    if let cause { parts.append("停止原因: \(cause.label)") }
    if let exitCode { parts.append("終了コード: \(exitCode)") }
    if let signal { parts.append("シグナル: \(signal)") }
    let header = parts.isEmpty ? "ACP プロセス終了" : "ACP プロセス終了（\(parts.joined(separator: "、"))）"
    let trimmed = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? header : "\(header)\n\(trimmed)"
  }
}

enum HarnessRequiredCapability: String, Equatable, Sendable {
  case resume
  case systemPromptAppend
}

enum HarnessACPError: Error, LocalizedError, Equatable, Sendable {
  static let quotaExceededCode: Int64 = -32003

  case executableNotFound(String)
  case spawnFailed(executable: String, errno: Int32)
  case unsupportedProtocolVersion(HarnessJSONValue?)
  case unsupportedCapability(HarnessRequiredCapability)
  case invalidResponse(method: String, detail: String)
  case rpcError(method: String, code: Int64, message: String, data: HarnessJSONValue? = nil)
  case modelOptionUnavailable(requested: String)
  case approvalModeUnavailable(preferred: [String], detail: String?)
  case processExited(HarnessACPExitReason)
  case connectionClosed

  var errorDescription: String? {
    switch self {
    case .executableNotFound(let executable):
      "ACP 実行ファイルが見つかりません: \(executable)"
    case .spawnFailed(let executable, let code):
      "ACP プロセスを起動できません（\(executable)）: \(String(cString: strerror(code)))"
    case .unsupportedProtocolVersion(let version):
      "未対応の ACP プロトコルバージョンです: \(String(describing: version))"
    case .unsupportedCapability(.resume):
      "必須機能 sessionCapabilities.resume が申告されていません。"
    case .unsupportedCapability(.systemPromptAppend):
      "必須機能 systemPrompt append が申告されていません。"
    case .invalidResponse(let method, let detail):
      "ACP 応答が不正です（\(method)）: \(detail)"
    case .rpcError(let method, let code, let message, _):
      "ACP RPC エラー（\(method), code \(code)）: \(message)"
    case .modelOptionUnavailable(let requested):
      "モデル設定項目が存在しないため、モデル \(requested) を指定できません。"
    case .approvalModeUnavailable(let preferred, let detail):
      if let detail, !detail.isEmpty {
        "承認モード（\(preferred.joined(separator: ", "))）を適用できません: \(detail)"
      } else {
        "承認モード（\(preferred.joined(separator: ", "))）に対応する設定項目または選択肢が存在しません。"
      }
    case .processExited(let reason):
      reason.description
    case .connectionClosed:
      "ACP 接続は終了しています。"
    }
  }
}
