import Foundation

enum HarnessProcessState: Equatable, Sendable {
  case none
  case connecting
  case ready
  case closing
}

@MainActor
protocol HarnessSessionHost: AnyObject {
  var isClosing: Bool { get }
  var onQuotaModelHintsSourceChanged: (@MainActor () -> Void)? { get }
  var cwd: String { get }
  var approvalPolicy: HarnessApprovalPolicy { get }
  var approvalPolicyRevision: UInt64 { get }
  var isApprovalPolicySwitching: Bool { get }
  func effortPolicy(
    for kind: HarnessAgentKind, connected: HarnessProbeSource?
  ) -> HarnessEffortPolicy
  var adapterLauncher: HarnessAdapterLauncher { get }
  func installationGeneration(for kind: HarnessAgentKind) -> UInt64
  var contextProvider: HarnessContextProvider { get }
  var relayBinaryPath: String? { get }
  var processTiming: HarnessProcess.Timing { get }
  var originEnvironment: [String: String] { get }
  var processRecorder: HarnessProcessRecorder? { get }
  var now: () -> Date { get }
  var monotonicNow: () -> TimeInterval { get }

  func makeToolExposure(for session: HarnessSession, token: UInt64) -> HarnessToolExposure
  func storedCommands(for kind: HarnessAgentKind) -> [HarnessACPAvailableCommand]
  func lastHandoffBlock(for session: HarnessSession) -> String?
  func handlePermission(
    _ request: HarnessACPPermissionRequest,
    for session: HarnessSession
  ) async -> HarnessACPPermissionOutcome
  func onSessionCommitted(_ session: HarnessSession, entries: [HarnessEntry])
  func onSessionPendingChanged(_ session: HarnessSession, emitsLiveProgress: Bool)
  func onSessionStateChanged(_ session: HarnessSession)
  func onSessionConnectionChanged()
  func onSessionConnected(_ session: HarnessSession, modelChoice: HarnessModelChoice?)
  func onSessionConfigUpdated(_ session: HarnessSession, modelChoice: HarnessModelChoice?)
  func onSessionCommandsUpdated(_ session: HarnessSession)
  func onSessionTurnEnded(_ session: HarnessSession, result: HarnessTurnResult)
  func onChildConnectFailed(_ session: HarnessSession, reason: String)
  func onChildApprovalPolicySyncFailed(_ session: HarnessSession, reason: String)
  func onRootApprovalPolicyDowngraded(to policy: HarnessApprovalPolicy)
  func onTopSessionExited(_ reason: HarnessACPExitReason)
  func onRootStartingInboxEnqueued()
  func onSessionContextUsageChanged(_ session: HarnessSession)
  func onSessionUsageSignal(_ signal: HarnessUsageSignal)
  func onSessionQuotaExceededSignal(
    _ signal: HarnessUsageSignal
  ) -> HarnessUsageStore.RuntimeQuotaRecordOutcome?
  func verifyAgyQuotaExhaustion(
    forModel modelId: String?, usage: HarnessAgyUsageCommand
  ) async -> HarnessAgyExhaustionVerification
  func autoFallbackBeforeTurn(_ session: HarnessSession) async -> HarnessPreTurnFallbackOutcome
  func handleTurnQuotaExceeded(
    _ session: HarnessSession,
    failure: HarnessTurnFailure,
    recordOutcome: HarnessUsageStore.RuntimeQuotaRecordOutcome?,
    budget: inout ActiveTurnBudget
  ) async -> HarnessTurnQuotaHandling
  func processRecoveryProbe(for session: HarnessSession) async
  func unavailableContinuationReason(
    _ session: HarnessSession, budget: ActiveTurnBudget
  ) -> HarnessAutoFallbackReason?
  func continueDeliveredTurn(
    _ session: HarnessSession, budget: inout ActiveTurnBudget, reason: HarnessAutoFallbackReason
  ) async -> HarnessTurnQuotaHandling
  func holdContinuationIfUnavailable(_ session: HarnessSession) -> Bool
  func sendEffortBeforeTurn(_ session: HarnessSession) async -> Bool
  func emitHook(_ notification: HarnessHookNotification, for session: HarnessSession)
}

struct HarnessHeldReport: Equatable, Sendable {
  let text: String
  let entryCount: Int
}

@MainActor
final class HarnessSession {
  let id: String
  let seq: Int
  var kind: HarnessAgentKind
  weak var parent: HarnessSession?
  let agentIdentity: HarnessAgentIdentity?
  private(set) var transcript: HarnessTranscript
  let autoFallbackDisabled: Bool
  var recoveryWait: HarnessSessionRecoveryWait?
  var fallbackCycle = FallbackCycleLedger()
  var pendingTurnContinuation:
    (budget: ActiveTurnBudget, continuation: HarnessMessages.AutoFallbackContinuation)?

  var requestedInitialModel: String?
  let requestedInitialModelMode: HarnessACPInitialModelMode
  let resumedModelMode: HarnessACPInitialModelMode
  var initialAgentDefinition: HarnessAgentDefinition?
  var currentModel: String? {
    didSet { if oldValue != currentModel { currentModelRevision &+= 1 } }
  }
  var currentModelRevision: UInt64 = 0
  let initialEffort: HarnessEffortChoice?
  private(set) var desiredEffort: String?
  private(set) var effortAwaitsNextTurn = false
  var agentSession: AgentSession
  var process: HarnessProcessState = .none
  var inbox: [HarnessInboxItem] = []
  var waits: [HarnessWait] = []
  var heldReports: [HarnessHeldReport] = []
  var turn: HarnessTurnState?
  var activityStartedAt: Date?
  var opening = false
  var openCancelled = false
  var configChange: HarnessConfigChange?
  var effortQuery: Task<String?, Never>?
  var appliedApprovalRevision: UInt64 = 0
  var isPreTurnApprovalSyncing = false
  var preTurnApprovalSyncWaiters: [CheckedContinuation<Void, Never>] = []
  var stopped = false
  var hasFailedInitialConnect = false
  var connection: HarnessACPConnection?
  var mcpServer: HarnessMCPServer?
  var mcpConnectionNames: HarnessMCPConnectionNames = [:]
  var closingConnections: [ClosingConnection] = []
  var closingMCPServers: [HarnessMCPServer] = []
  var closeConnectionWaiters: [CheckedContinuation<Void, Never>] = []
  var connectionToken: UInt64 = 0
  var lastAllocatedConnectionToken: UInt64 = 0
  var lastHandoffToken: UInt64?
  var connectionReplacement: ConnectionReplacement?
  var replacementSettleWaiters: [CheckedContinuation<Void, Never>] = []
  var activeConnectCount = 0
  var pendingConnect: PendingConnect?
  var connectTask: Task<EstablishedConnection, Error>?
  var pumpTask: Task<Void, Never>?
  var stopTask: Task<Void, Never>?
  var openContinuation: CheckedContinuation<Void, Error>?
  var latestModelChoice: HarnessModelChoice?
  var contextUsage: HarnessContextUsage?
  var agyVerifyTask: Task<HarnessAgyExhaustionVerification, Never>?
  var activeAsyncToolCancellers: [UUID: () -> Void] = [:]
  weak var host: HarnessSessionHost?

  init(config: Config, host: HarnessSessionHost) {
    self.id = config.id
    self.seq = config.seq
    self.kind = config.kind
    self.parent = config.parent
    self.agentIdentity = config.agentIdentity
    self.requestedInitialModel = config.requestedInitialModel
    self.requestedInitialModelMode = config.requestedInitialModelMode
    self.resumedModelMode = config.resumedModelMode
    self.initialAgentDefinition = config.initialAgentDefinition
    self.currentModel = config.restoredModel
    self.initialEffort = config.effort
    self.desiredEffort = config.restoredAgentSessionId == nil ? nil : config.effort?.effort
    self.agentSession = AgentSession(restored: config.restoredAgentSessionId)
    self.transcript = HarnessTranscript(restored: config.restoredEntries)
    self.autoFallbackDisabled = config.autoFallbackDisabled
    self.host = host
  }

  var parentId: String? { parent?.id }
  var agent: String? { agentIdentity?.name }
  var agentSource: HarnessExtensionSource? { agentIdentity?.source }
  var isRoot: Bool { parent == nil }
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
  var currentExposedTools: Set<String> { mcpServer?.exposedToolNameSet ?? [] }
  var currentTranscriptExcludedTools: Set<String> { mcpServer?.transcriptExcludedToolNameSet ?? [] }
  var currentModelChoice: HarnessModelChoice? {
    guard let choice = connection?.modelChoice(), choice.isAuthoritative else {
      return latestModelChoice
    }
    return choice
  }

  var cliCommands: [HarnessCLICommand] {
    kind.cliCommands(
      from: connection?.latestAvailableCommands ?? host?.storedCommands(for: kind) ?? [])
  }

  var isAdapterInUse: Bool {
    isPrimaryConnectionInUse || !closingConnections.isEmpty || connectionReplacement != nil
  }

  var isPendingUnconnectedChild: Bool {
    !isRoot && agentSessionId == nil && !hasFailedInitialConnect
  }

  var isInitialConnectFailure: Bool {
    hasFailedInitialConnect
      || (!isRoot && agentSessionId == nil && process == .none && !opening && !hasStartingInbox)
  }

  var isConnecting: Bool { process == .connecting || isReplacingConnection }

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

    switch transcript.committed.lastBoundary {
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
      agent: agent,
      agentSource: agentSource,
      model: currentModel,
      effort: usedEffort,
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

  func enqueue(
    id: UUID = UUID(), delivery: HarnessDelivery, answers: HarnessWait?, startsTurn: Bool,
    retryLimit: HarnessAgyManualRetry.Limit? = nil
  ) {
    if let answers { removeWait(answers) }
    inbox.append(
      HarnessInboxItem(id: id, delivery: delivery, startsTurn: startsTurn, retryLimit: retryLimit))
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
    guard !trimmed.isEmpty else { return }
    heldReports.append(HarnessHeldReport(text: trimmed, entryCount: transcript.committed.count))
  }

  func takeHeldReportsOnly() -> String? {
    guard !heldReports.isEmpty else { return nil }
    let joined = heldReports.map(\.text).joined(separator: "\n\n")
    heldReports.removeAll()
    return joined
  }

  func takeJoinedReportBody() -> String {
    var parts = heldReports.map(\.text)
    heldReports.removeAll()
    let last = transcript.finalMessage()
    if !last.isEmpty { parts.append(last) }
    return parts.joined(separator: "\n\n")
  }

  func restoreHistory(_ entries: [HarnessEntry]) {
    transcript = HarnessTranscript(restored: entries)
    waits.removeAll()
    heldReports.removeAll()
    inbox.removeAll()
    for delivery in entries.undeliveredForNextTurn {
      enqueueRestored(delivery: delivery)
    }
  }

  func appendCommitted(_ entry: HarnessEntry) {
    let effect = transcript.add(entry)
    emitEffect(effect)
  }

  func applyModelSwitch(actual: String, choice: HarnessModelChoice, desiredEffort: String?) {
    currentModel = actual
    latestModelChoice = choice
    setDesiredEffort(desiredEffort)
  }

  func setDesiredEffort(_ effort: String?, awaitingNextTurn: Bool = false) {
    desiredEffort = effort
    effortAwaitsNextTurn = awaitingNextTurn
  }

  func cancelConnection() {
    connection?.cancel()
    cancelPendingTurnWork()
  }

  func cancelConnectTask() {
    connectTask?.cancel()
    connectionReplacement?.task.cancel()
  }

  func cancelReconnecting() {
    guard !isRoot, agentSessionId != nil, process == .connecting else { return }
    advanceConnectionToken()
    pendingConnect = nil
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
