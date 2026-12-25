import Foundation

enum HarnessProcessState: Equatable, Sendable {
  case none
  case connecting
  case ready
  case closing
}

struct HarnessInboxItem: Equatable, Sendable {
  let delivery: HarnessDelivery
  var startsTurn: Bool
}

@MainActor
protocol HarnessSessionHost: AnyObject {
  var isClosing: Bool { get }
  var cwd: String { get }
  var approvalPolicy: HarnessApprovalPolicy { get }
  var approvalPolicyRevision: UInt64 { get }
  var isApprovalPolicySwitching: Bool { get }
  var adapterLauncher: HarnessAdapterLauncher { get }
  var contextProvider: HarnessContextProvider { get }
  var relayBinaryPath: String? { get }
  var processTiming: HarnessProcess.Timing { get }
  var processRecorder: HarnessProcessRecorder? { get }
  var now: () -> Date { get }
  var monotonicNow: () -> TimeInterval { get }

  func makeToolExposure(for session: HarnessSession, token: UInt64) -> HarnessToolExposure
  func lastHandoffBlock(for session: HarnessSession) -> String?
  func handlePermission(
    _ request: HarnessACPPermissionRequest,
    for session: HarnessSession
  ) async -> HarnessACPPermissionOutcome
  func onSessionCommitted(_ session: HarnessSession, entries: [HarnessEntry])
  func onSessionPendingChanged(_ session: HarnessSession, emitsLiveProgress: Bool)
  func onSessionStateChanged(_ session: HarnessSession)
  func onSessionConnected(_ session: HarnessSession, modelChoice: HarnessModelChoice?)
  func onSessionConfigUpdated(_ session: HarnessSession, modelChoice: HarnessModelChoice?)
  func onSessionTurnEnded(_ session: HarnessSession, result: HarnessTurnResult)
  func onChildConnectFailed(_ session: HarnessSession, reason: String)
  func onChildApprovalPolicySyncFailed(_ session: HarnessSession, reason: String)
  func onRootApprovalPolicyDowngraded(to policy: HarnessApprovalPolicy)
  func onTopSessionExited(_ reason: HarnessACPExitReason)
  func onRootStartingInboxEnqueued()
  func onSessionContextUsageChanged(_ session: HarnessSession)
  func onSessionUsageSignal(_ signal: HarnessUsageSignal)
  func verifyAgyQuotaExhaustion(forModel modelId: String?) async -> HarnessAgyExhaustionVerification
  func autoFallbackBeforeTurn(_ session: HarnessSession) async -> HarnessPreTurnFallbackOutcome
  func handleTurnQuotaExceeded(
    _ session: HarnessSession, failure: HarnessTurnFailure, budget: ActiveTurnBudget
  ) async -> HarnessTurnQuotaHandling
  func processRecoveryProbe(for session: HarnessSession) async
  /// 非ブロックのライフサイクルフックを発火する。
  func emitHook(_ notification: HarnessHookNotification, for session: HarnessSession)
}

/// 単一 ACP セッション（親は常駐、子・孫は自動休止して `session/resume` で復元）。
@MainActor
final class HarnessSession {
  struct Config {
    let id: String
    let seq: Int
    let kind: HarnessAgentKind
    let parent: HarnessSession?
    let roleIdentity: HarnessRoleIdentity?
    let requestedInitialModel: String?
    let requestedInitialModelMode: HarnessACPInitialModelMode
    let restoredModel: String?
    /// つなぎ直すときの、今のモデルの適用のしかた。
    let resumedModelMode: HarnessACPInitialModelMode
    let restoredAgentSessionId: String?
    let restoredEntries: [HarnessEntry]
    let initialRoleDefinition: HarnessRoleDefinition?
    let autoFallbackDisabled: Bool

    init(
      id: String,
      seq: Int,
      kind: HarnessAgentKind,
      parent: HarnessSession?,
      roleIdentity: HarnessRoleIdentity?,
      requestedInitialModel: String?,
      requestedInitialModelMode: HarnessACPInitialModelMode = .required,
      restoredModel: String?,
      resumedModelMode: HarnessACPInitialModelMode = .fallbackToCurrent,
      restoredAgentSessionId: String?,
      restoredEntries: [HarnessEntry],
      initialRoleDefinition: HarnessRoleDefinition?,
      autoFallbackDisabled: Bool = false
    ) {
      self.id = id
      self.seq = seq
      self.kind = kind
      self.parent = parent
      self.roleIdentity = roleIdentity
      self.requestedInitialModel = requestedInitialModel
      self.requestedInitialModelMode = requestedInitialModelMode
      self.restoredModel = restoredModel
      self.resumedModelMode = resumedModelMode
      self.restoredAgentSessionId = restoredAgentSessionId
      self.restoredEntries = restoredEntries
      self.initialRoleDefinition = initialRoleDefinition
      self.autoFallbackDisabled = autoFallbackDisabled
    }
  }

  let id: String
  let seq: Int
  /// 担当 CLI。セッション内ハンドオフ（親・子共通）の確定時に差し替わる。
  var kind: HarnessAgentKind
  weak var parent: HarnessSession?
  let roleIdentity: HarnessRoleIdentity?
  let transcript: HarnessTranscript
  /// 明示指定の CLI・モデルで起動した（枠切れでも自動で引き継がず、親は止まり、子は失敗を親へ返す）。
  let autoFallbackDisabled: Bool
  /// 優先順の全候補が使えず、回復を待っている（メモリ上のみ）。
  var recoveryWait: HarnessSessionRecoveryWait?
  /// 現在の論理ターン（待機サイクル）で試した候補。
  var fallbackCycle = FallbackCycleLedger()
  /// 自動引き継ぎ・回復再開の後に同じ論理ターンを続けるプロンプト。
  var pendingTurnContinuation: (budget: ActiveTurnBudget, prompt: String)?

  var requestedInitialModel: String?
  let requestedInitialModelMode: HarnessACPInitialModelMode
  let resumedModelMode: HarnessACPInitialModelMode
  var initialRoleDefinition: HarnessRoleDefinition?
  var currentModel: String?
  var agentSessionId: String?
  var process: HarnessProcessState = .none
  var inbox: [HarnessInboxItem] = []
  var waits: [HarnessWait] = []
  var heldReports: [String] = []
  var turn: HarnessTurnState?
  var activityStartedAt: Date?
  var opening = false
  var openCancelled = false
  var isModelSwitching = false
  var appliedApprovalRevision: UInt64 = 0
  var isPreTurnApprovalSyncing = false
  var preTurnApprovalSyncWaiters: [CheckedContinuation<Void, Never>] = []
  var stopped = false
  var hasFailedInitialConnect = false
  var connection: HarnessACPConnection?
  var mcpServer: HarnessMCPServer?
  var closingConnections: [ClosingConnection] = []
  var closingMCPServers: [HarnessMCPServer] = []
  var closeConnectionWaiters: [CheckedContinuation<Void, Never>] = []
  var connectionToken: UInt64 = 0
  var lastAllocatedConnectionToken: UInt64 = 0
  var inFlightHandoff: InFlightHandoff?
  var handoffSettleWaiters: [CheckedContinuation<Void, Never>] = []
  var activeConnectCount = 0
  /// 主接続を確立するタスク。起動コマンドの解決（導入の完了待ちを含む）から接続の確立までを含む。
  var connectTask: Task<EstablishedConnection, Error>?
  var pumpTask: Task<Void, Never>?
  var stopTask: Task<Void, Never>?
  var openContinuation: CheckedContinuation<Void, Error>?
  var latestModelChoice: HarnessModelChoice?
  /// 直近の `usage_update` によるコンテキスト使用量（非永続。親ハンドオフ確定で消える）。
  var contextUsage: HarnessContextUsage?
  /// `agy` の警告文言を受けたターン末尾の利用枠裏取り（中断・停止で待機を打ち切る）。
  var agyVerifyTask: Task<HarnessAgyExhaustionVerification, Never>?
  /// `await` を挟む MCP ツール呼び出しの取消口（中断・停止・接続世代交代で全件打ち切る）。
  var activeAsyncToolCancellers: [UUID: () -> Void] = [:]
  weak var host: HarnessSessionHost?

  init(config: Config, host: HarnessSessionHost) {
    self.id = config.id
    self.seq = config.seq
    self.kind = config.kind
    self.parent = config.parent
    self.roleIdentity = config.roleIdentity
    self.requestedInitialModel = config.requestedInitialModel
    self.requestedInitialModelMode = config.requestedInitialModelMode
    self.resumedModelMode = config.resumedModelMode
    self.initialRoleDefinition = config.initialRoleDefinition
    self.currentModel = config.restoredModel
    self.agentSessionId = config.restoredAgentSessionId
    self.transcript = HarnessTranscript(restored: config.restoredEntries)
    self.autoFallbackDisabled = config.autoFallbackDisabled
    self.host = host
  }

  var parentId: String? { parent?.id }
  var role: String? { roleIdentity?.name }
  var roleSource: HarnessRoleSource? { roleIdentity?.source }
  var isRoot: Bool { parent == nil }
  /// 親（`s1`）を 0 とする深さ。上限に達したセッションは子を起動できない。
  nonisolated static let maxNestingDepth = 10
  var nestingDepth: Int {
    var depth = 0
    var cursor = parent
    while let current = cursor {
      depth += 1
      cursor = current.parent
    }
    return depth
  }
  var canSpawnChildByDepth: Bool { nestingDepth < Self.maxNestingDepth }
  var hasStartingInbox: Bool { inbox.contains(where: \.startsTurn) }
  var hasPendingTurnContinuation: Bool {
    !stopped && (process == .ready || process == .closing) && pendingTurnContinuation != nil
  }
  var hasForcedFailureInLineage: Bool {
    var cursor: HarnessSession? = self
    while let current = cursor {
      if current.turn?.forcedFailureReason != nil { return true }
      cursor = current.parent
    }
    return false
  }
  var acceptsTools: Bool {
    turn != nil && turn?.cancelled == nil && !stopped && !hasForcedFailureInLineage
  }
  /// 自動許可の対象になる公開中の自前ツール。
  var currentExposedTools: Set<String> { mcpServer?.exposedToolNameSet ?? [] }
  /// 専用の確定エントリを持つため、通常のツール履歴へ記録しない自前ツール。
  var currentTranscriptExcludedTools: Set<String> {
    mcpServer?.transcriptExcludedToolNameSet ?? []
  }
  var currentModelChoice: HarnessModelChoice? { connection?.modelChoice() ?? latestModelChoice }

  /// 起動・稼働・終了処理（`cancelReconnecting` 後の `conn.close()` 待機・親ハンドオフ接続を含む）でアダプタを使用中か。
  var isAdapterInUse: Bool {
    isPrimaryConnectionInUse || !closingConnections.isEmpty || inFlightHandoff != nil
  }

  /// 初回接続の完了前に中断・撤去されるべき未接続の子セッションかどうか。
  var isPendingUnconnectedChild: Bool {
    !isRoot && agentSessionId == nil && !hasFailedInitialConnect
  }

  var isInitialConnectFailure: Bool {
    hasFailedInitialConnect
      || (!isRoot && agentSessionId == nil && process == .none && !opening && !hasStartingInbox)
  }

  /// 主接続、またはセッション内ハンドオフの新 CLI 接続を確立中か（11 値状態の接続中と連続稼働の共通条件）。
  var isConnecting: Bool { process == .connecting || isHandoffInProgress }

  func state(hasPermission: Bool) -> HarnessSessionState {
    if isConnecting { return .connecting }
    if !stopped, recoveryWait != nil { return .waitingRecovery }
    if turn != nil { return hasPermission ? .permission : .working }
    if hasPendingTurnContinuation || (!stopped && process == .ready && hasStartingInbox) {
      return .working
    }
    if !stopped, opening || hasStartingInbox { return .connecting }
    if waits.contains(where: Self.isUserWait) { return .waitingUser }
    if waits.contains(.parent) { return .waitingParent }
    if !waits.isEmpty { return .waitingChild }

    switch transcript.lastBoundary() {
    case .outcome(.failed):
      return .failed
    case .cancelled, .outcome(.cancelled):
      return .cancelled
    case .outcome(.completed(_, let reportedTo, _, _)) where !isRoot && reportedTo != nil:
      return .done
    default:
      return .idle
    }
  }

  func snapshot(hasPermission: Bool) -> HarnessSessionSnapshot {
    HarnessSessionSnapshot(
      id: id,
      seq: seq,
      kind: kind,
      parentId: parentId,
      role: role,
      roleSource: roleSource,
      model: currentModel,
      agentSessionId: agentSessionId,
      state: state(hasPermission: hasPermission),
      waits: waits,
      isConnected: process == .ready,
      recoveryWait: recoveryWait.map {
        HarnessRecoveryWaitSnapshot(earliestRecoveryAt: $0.earliestRecoveryAt)
      }
    )
  }

  func openWait(_ wait: HarnessWait) {
    if !waits.contains(wait) {
      waits.append(wait)
    }
  }

  func waitsFor(_ wait: HarnessWait) -> Bool {
    waits.contains(wait)
  }

  func removeWait(_ wait: HarnessWait) {
    waits.removeAll { $0 == wait }
  }

  func closeWaits() -> [HarnessWait] {
    let closed = waits
    waits.removeAll()
    return closed
  }

  func enqueue(delivery: HarnessDelivery, answers: HarnessWait?, startsTurn: Bool) {
    if let answers { removeWait(answers) }
    inbox.append(HarnessInboxItem(delivery: delivery, startsTurn: startsTurn))
    if isRoot, startsTurn {
      host?.onRootStartingInboxEnqueued()
    }
    if startsTurn {
      reconcile()
    }
  }

  func enqueueRestored(delivery: HarnessDelivery) {
    inbox.append(HarnessInboxItem(delivery: delivery, startsTurn: false))
  }

  func nonNoticeInboxDeliveries() -> [HarnessDelivery] {
    inbox.map(\.delivery).filter { $0.kind != .notice }
  }

  func appendHeldReport(_ text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { heldReports.append(trimmed) }
  }

  func takeHeldReportsOnly() -> String? {
    guard !heldReports.isEmpty else { return nil }
    let joined = heldReports.joined(separator: "\n\n")
    heldReports.removeAll()
    return joined
  }

  func takeJoinedReportBody() -> String {
    var parts = heldReports
    heldReports.removeAll()
    let last = transcript.finalMessage()
    if !last.isEmpty { parts.append(last) }
    return parts.joined(separator: "\n\n")
  }

  func appendCommitted(_ entry: HarnessEntry) {
    let effect = transcript.add(entry)
    emitEffect(effect)
  }

  func applyModelSwitch(actual: String, choice: HarnessModelChoice) {
    currentModel = actual
    latestModelChoice = choice
  }

  func cancelConnection() {
    connection?.cancel()
    cancelPendingTurnWork()
  }

  func cancelConnectTask() {
    connectTask?.cancel()
    inFlightHandoff?.task.cancel()
  }

  func cancelReconnecting() {
    guard !isRoot, agentSessionId != nil, process == .connecting else { return }
    advanceConnectionToken()
    connectTask?.cancel()
    connectTask = nil
    process = .none
    host?.onSessionStateChanged(self)
  }

  func markStopped() {
    stopped = true
    failOpen(HarnessHubError.hubClosed)
  }

  func emitEffect(_ effect: HarnessTranscript.Effect, emitsLiveProgress: Bool = true) {
    guard let host, !host.isClosing else { return }
    if !effect.appended.isEmpty {
      host.onSessionCommitted(self, entries: effect.appended)
    }
    if effect.pendingChanged {
      host.onSessionPendingChanged(self, emitsLiveProgress: emitsLiveProgress)
    }
  }

  static func isUserWait(_ wait: HarnessWait) -> Bool {
    if case .user = wait { return true }
    return false
  }
}
