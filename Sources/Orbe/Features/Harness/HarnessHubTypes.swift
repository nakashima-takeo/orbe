import Foundation

enum HarnessHubError: Error, LocalizedError, Equatable {
  case hubClosed
  case registryShuttingDown
  case invalidConversationId(String)
  case invalidWorkspaceRootPath
  case conversationAlreadyOpen(String)
  case conversationCurrentlyOpen(String)
  case invalidSavedConversation(String)
  case inquiryNotFound(String)
  case inquiryAnswerTypeMismatch(inquiryId: String)
  case invalidPermissionOption(inquiryId: String, optionId: String)
  case invalidQuestionAnswerCount(inquiryId: String, expected: Int, actual: Int)
  case toolRejected(message: String, reason: HarnessToolRejectReason?)
  case agentUnavailable(String)
  case folderMissing(String)
  case repositoryUntrusted(HarnessRepositoryTarget)

  var errorDescription: String? {
    switch self {
    case .hubClosed:
      "会話は終了しています。"
    case .registryShuttingDown:
      "会話レジストリの終了処理中です。"
    case .invalidConversationId(let id):
      "会話 ID が不正です: \(id)"
    case .invalidWorkspaceRootPath:
      "workspace のルートパスが空です。"
    case .conversationAlreadyOpen(let id):
      "会話はすでに起動中です: \(id)"
    case .conversationCurrentlyOpen(let id):
      "起動中または停止処理中の会話は削除できません: \(id)"
    case .invalidSavedConversation(let detail):
      "保存済み会話の構造が不正です: \(detail)"
    case .inquiryNotFound(let id):
      "問い合わせが見つかりません: \(id)"
    case .inquiryAnswerTypeMismatch(let id):
      "問い合わせ \(id) に対する回答種別が一致しません。"
    case .invalidPermissionOption(let inquiryId, let optionId):
      "許可要求 \(inquiryId) に選択肢 \(optionId) は存在しません。"
    case .invalidQuestionAnswerCount(let inquiryId, let expected, let actual):
      "質問 \(inquiryId) の回答数が一致しません（期待: \(expected)、実際: \(actual)）。"
    case .toolRejected(let message, _):
      message
    case .agentUnavailable(let reason):
      reason
    case .folderMissing(let folder):
      "フォルダが存在しません: \(folder)"
    case .repositoryUntrusted(let target):
      Self.untrustedMessage(target)
    }
  }

  private static func untrustedMessage(_ target: HarnessRepositoryTarget) -> String {
    let subject = target.scope.kind == .git ? "リポジトリ" : "フォルダ"
    let path = HarnessSettingsContext.abbreviateHomePath(target.worktreeRoot)
    return "信頼していない\(subject)です: \(path)。設定の「リポジトリの信頼」で信頼できます。"
  }
}

struct HarnessSessionSnapshot: Equatable, Sendable {
  let id: String
  let seq: Int
  let kind: HarnessAgentKind
  let parentId: String?
  let agent: String?
  let agentSource: HarnessExtensionSource?
  let model: String?
  let effort: String?
  let agentSessionId: String?
  let state: HarnessSessionState
  let waits: [HarnessWait]
  let isConnected: Bool
  var recoveryWait: HarnessRecoveryWaitSnapshot?
}

struct HarnessQueuedInput: Equatable, Identifiable, Sendable {
  let id: UUID
  let shown: String
  let isSendNowTarget: Bool
}

enum HarnessLivePhase: String, Equatable, Sendable {
  case idle
  case connecting
  case waitingResponse
  case thinking
  case runningTool
  case streaming
  case waitingChild
  case waitingRecovery
  case completed

  var isActive: Bool {
    switch self {
    case .connecting, .waitingResponse, .thinking, .runningTool, .streaming, .waitingRecovery:
      true
    case .idle, .waitingChild, .completed:
      false
    }
  }

  var tracksElapsedTime: Bool {
    isActive || self == .waitingChild
  }
}

struct HarnessLiveToolDetail: Equatable, Sendable {
  let verb: String
  let summary: String
}

struct HarnessSessionLiveProgress: Equatable, Sendable {
  let sessionId: String
  let phase: HarnessLivePhase
  let tool: HarnessLiveToolDetail?
  let turnStartedAt: Date?
}

enum HarnessHubEvent: Equatable {
  case entriesAppended(sessionId: String, entries: [HarnessEntry])
  case pendingChanged(sessionId: String)
  case liveProgressChanged(HarnessSessionLiveProgress)
  case contextUsageChanged(sessionId: String, usage: HarnessContextUsage?)
  case sessionsChanged
  case inquiriesChanged
  case unreadCompletionChanged(Bool)
  case titleChanged(String)
  case fatal(String)
  case recoveredInput([HarnessDelivery])
  case historyTruncated(sessionId: String, count: Int)
}

enum HarnessModelSwitchOrigin: Equatable, Sendable {
  case manual
  case automatic
}

enum HarnessSetModelResult: Equatable, Sendable {
  case switched(String)
  case rejected(String)
}

enum HarnessModelSwitchBlocker: Equatable, Sendable {
  case closing
  case switching
  case effortChanging
  case approvalPolicySwitching
  case notReady
  case turnActive
}

enum HarnessSetApprovalPolicyResult: Equatable, Sendable {
  case switched(HarnessApprovalPolicy)
  case rejected(String)
}

enum HarnessApprovalPolicySwitchBlocker: Equatable, Sendable {
  case closing
  case switching
  case modelSwitching
  case effortChanging
  case notReady
}

enum HarnessConversationOwner {
  case tab
  case job
}

struct HarnessHubOptions {
  private(set) var conversationId: String?
  let cwd: String
  let workspaceId: UUID
  let workspaceRootPath: String?
  let kind: HarnessAgentKind
  let model: String?
  let initialModelMode: HarnessACPInitialModelMode
  let effort: HarnessEffortChoice?
  let origin: HarnessConversationOrigin
  let agent: HarnessAgentDefinition?
  let autoFallbackDisabled: Bool
  let approvalPolicy: HarnessApprovalPolicy
  let adapterLauncher: HarnessAdapterLauncher
  private(set) var contextProvider: HarnessContextProvider?
  private(set) var store: HarnessConversationStore?
  let relayBinaryPath: String?
  let processTiming: HarnessProcess.Timing
  let cancelGrace: TimeInterval
  private(set) var onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
  let onFatal: ((String) -> Void)?
  private(set) var onUsageSignal: ((HarnessUsageSignal) -> Void)?
  let owner: HarnessConversationOwner
  let processRecorder: HarnessProcessRecorder?

  init(
    conversationId: String? = nil,
    cwd: String,
    workspaceId: UUID,
    workspaceRootPath: String? = nil,
    kind: HarnessAgentKind,
    model: String? = nil,
    initialModelMode: HarnessACPInitialModelMode = .required,
    effort: HarnessEffortChoice? = nil,
    origin: HarnessConversationOrigin = .manual,
    agent: HarnessAgentDefinition? = nil,
    autoFallbackDisabled: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    adapterLauncher: @escaping HarnessAdapterLauncher,
    contextProvider: HarnessContextProvider? = nil,
    store: HarnessConversationStore? = nil,
    relayBinaryPath: String? = nil,
    processTiming: HarnessProcess.Timing = .default,
    cancelGrace: TimeInterval = HarnessHub.defaultCancelGrace,
    onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)? = nil,
    onFatal: ((String) -> Void)? = nil,
    onUsageSignal: ((HarnessUsageSignal) -> Void)? = nil,
    owner: HarnessConversationOwner = .tab,
    processRecorder: HarnessProcessRecorder? = nil
  ) {
    self.conversationId = conversationId
    self.cwd = cwd
    self.workspaceId = workspaceId
    self.workspaceRootPath = workspaceRootPath
    self.kind = kind
    self.model = model
    self.initialModelMode = initialModelMode
    self.effort = effort
    self.origin = origin
    self.agent = agent
    self.autoFallbackDisabled = autoFallbackDisabled
    self.approvalPolicy = approvalPolicy
    self.adapterLauncher = adapterLauncher
    self.contextProvider = contextProvider
    self.store = store
    self.relayBinaryPath = relayBinaryPath
    self.processTiming = processTiming
    self.cancelGrace = cancelGrace
    self.onModelChoiceUpdated = onModelChoiceUpdated
    self.onFatal = onFatal
    self.onUsageSignal = onUsageSignal
    self.owner = owner
    self.processRecorder = processRecorder
  }

  func withResolvedRegistryWiring(
    conversationId: String,
    contextProvider: HarnessContextProvider,
    store: HarnessConversationStore?,
    onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)?,
    onUsageSignal: ((HarnessUsageSignal) -> Void)?
  ) -> HarnessHubOptions {
    var options = self
    options.conversationId = conversationId
    options.contextProvider = contextProvider
    options.store = store
    options.onModelChoiceUpdated = onModelChoiceUpdated
    options.onUsageSignal = onUsageSignal
    return options
  }
}

struct HarnessHubResumeOptions {
  let model: String?
  let approvalPolicy: HarnessApprovalPolicy?
  let pinnedModelMode: HarnessACPInitialModelMode
  let adapterLauncher: HarnessAdapterLauncher
  private(set) var contextProvider: HarnessContextProvider?
  let contextWorkspaceId: UUID?
  let contextWorkspaceRootPath: String?
  private(set) var store: HarnessConversationStore?
  let relayBinaryPath: String?
  let processTiming: HarnessProcess.Timing
  let cancelGrace: TimeInterval
  private(set) var onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
  let onFatal: ((String) -> Void)?
  private(set) var onUsageSignal: ((HarnessUsageSignal) -> Void)?
  let owner: HarnessConversationOwner
  let processRecorder: HarnessProcessRecorder?

  init(
    model: String? = nil,
    approvalPolicy: HarnessApprovalPolicy? = nil,
    pinnedModelMode: HarnessACPInitialModelMode = .fallbackToCurrent,
    adapterLauncher: @escaping HarnessAdapterLauncher,
    contextProvider: HarnessContextProvider? = nil,
    contextWorkspaceId: UUID? = nil,
    contextWorkspaceRootPath: String? = nil,
    store: HarnessConversationStore? = nil,
    relayBinaryPath: String? = nil,
    processTiming: HarnessProcess.Timing = .default,
    cancelGrace: TimeInterval = HarnessHub.defaultCancelGrace,
    onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)? = nil,
    onFatal: ((String) -> Void)? = nil,
    onUsageSignal: ((HarnessUsageSignal) -> Void)? = nil,
    owner: HarnessConversationOwner = .tab,
    processRecorder: HarnessProcessRecorder? = nil
  ) {
    self.model = model
    self.approvalPolicy = approvalPolicy
    self.pinnedModelMode = pinnedModelMode
    self.adapterLauncher = adapterLauncher
    self.contextProvider = contextProvider
    self.contextWorkspaceId = contextWorkspaceId
    self.contextWorkspaceRootPath = contextWorkspaceRootPath
    self.store = store
    self.relayBinaryPath = relayBinaryPath
    self.processTiming = processTiming
    self.cancelGrace = cancelGrace
    self.onModelChoiceUpdated = onModelChoiceUpdated
    self.onFatal = onFatal
    self.onUsageSignal = onUsageSignal
    self.owner = owner
    self.processRecorder = processRecorder
  }

  func modelMode(of session: HarnessSavedSession) -> HarnessACPInitialModelMode {
    session.parentId == nil && session.autoFallbackDisabled ? pinnedModelMode : .fallbackToCurrent
  }

  func withResolvedRegistryWiring(
    contextProvider: HarnessContextProvider,
    store: HarnessConversationStore?,
    onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)?,
    onUsageSignal: ((HarnessUsageSignal) -> Void)?
  ) -> HarnessHubResumeOptions {
    var options = self
    options.contextProvider = contextProvider
    options.store = store
    options.onModelChoiceUpdated = onModelChoiceUpdated
    options.onUsageSignal = onUsageSignal
    return options
  }
}
