import Foundation

@MainActor
final class HarnessHub: HarnessSessionHost {
  nonisolated static let defaultCancelGrace: TimeInterval = 0.5

  let conversationId: String
  let cwd: String
  let workspaceId: UUID
  let contextWorkspaceId: UUID
  let workspaceRootPath: String
  let origin: HarnessConversationOrigin
  let owner: HarnessConversationOwner
  let processRecorder: HarnessProcessRecorder?
  let adapterLauncher: HarnessAdapterLauncher
  let contextProvider: HarnessContextProvider
  let store: HarnessConversationStore?
  let relayBinaryPath: String?
  let processTiming: HarnessProcess.Timing
  let cancelGrace: TimeInterval
  let createdAt: Date

  var onModelChoiceUpdated: HarnessModelChoiceObserver?
  var onSessionModelChoiceRecorded:
    (@MainActor (HarnessProbeSource, HarnessModelChoice, HarnessCacheValidityScope) -> Void)?
  var onConnectionChanged: (@MainActor () -> Void)?
  var onQuotaModelHintsSourceChanged: (@MainActor () -> Void)?
  var nextModelChoiceObservationSeq: (@MainActor () -> UInt64)?
  var onFatal: ((String) -> Void)?
  var onUsageSignal: ((HarnessUsageSignal) -> Void)? {
    didSet { usageSignalWithOutcome = nil }
  }
  var usageSignalWithOutcome:
    (@MainActor (HarnessUsageSignal) -> HarnessUsageStore.RuntimeQuotaRecordOutcome?)?
  var onFatalShutdownStarted: ((Task<Void, Never>) -> Void)?
  var agyQuotaVerifier:
    (@MainActor (String?, HarnessAgyUsageCommand) async -> HarnessAgyExhaustionVerification)?
  var listModelsProvider: (@MainActor (HarnessListModelsInput) async throws -> String)?
  var fallbackLaunchContextProvider: (@MainActor () -> HarnessFallbackLaunchContext?)?
  var installationGenerationProvider: (@MainActor (HarnessAgentKind) -> UInt64)?
  var probeSourceProvider: (@MainActor (HarnessAgentKind) -> HarnessProbeSource?)?
  var agentModelOptionsProvider:
    (@MainActor (HarnessAgentKind, HarnessSession) -> HarnessModelCatalogResolvedOptions)?
  var effortCandidatesProvider: (@MainActor (HarnessAgentKind, String) -> HarnessEffortCandidates?)?
  var agentModelOptionsProbe:
    (
      @MainActor (HarnessAgentKind, HarnessModelProbeCondition) async ->
        HarnessModelProbeResponse?
    )?
  var onManualModelSelection: (@MainActor (HarnessAgentKind, String?) -> Void)?
  var effortPolicyProvider:
    (@MainActor (HarnessAgentKind, HarnessProbeSource?) -> HarnessEffortPolicy)?
  var onEffortObserved: (@MainActor (HarnessEffortObservation) -> Void)?
  var now: () -> Date = { Date() }
  var monotonicNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  var recoveryServices = HarnessRecoveryServices.standalone
  private var verifiedModelChoices: [HarnessAgentKind: VerifiedModelChoice] = [:]
  private(set) var adapterConfigurationGenerations: [HarnessAgentKind: UInt64] = [:]
  private(set) var modelChoiceObservationSeqByKind: [HarnessAgentKind: UInt64] = [:]
  var pendingAgyRetry: PendingAgyRetry?
  var rootExhaustedStopBanner: HarnessFallbackExhaustedDetail?
  var nextTurnModel: HarnessNextTurnModel?
  var lastRecoveryWaitGeneration: UInt64 = 0
  var suppressingModelOptionsSessionId: String?
  var approvalPolicySwitchWaiters: [CheckedContinuation<Void, Never>] = []
  var stricteningPermissionWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
  var activePermissionHooks: [UUID: ActivePermissionHook] = [:]
  var didEmitSessionEnd = false
  var hookRunner: HarnessHookRunner?

  private(set) var title: String
  private(set) var updatedAt: Date
  var approvalPolicy: HarnessApprovalPolicy
  var approvalPolicyRevision: UInt64 = 0
  var approvalPolicySwitchTarget: HarnessApprovalPolicy? {
    didSet {
      if approvalPolicySwitchTarget == nil { resumeApprovalPolicySwitchWaiters() }
    }
  }
  private(set) var hasUnreadCompletion = false
  private(set) var isMaterialized: Bool
  private(set) var hasEstablishedConnection = false
  var closing = false
  var isClosing: Bool { closing }
  var isShutdownComplete = false
  var didRecordClosure = false

  var sessionList: [HarnessSession] = []
  var sessionById: [String: HarnessSession] = [:]
  var stoppingSessions: [HarnessSession] = []
  var sessionSeq: Int
  let inquiryQueue = HarnessInquiryQueue()
  let groupTracker = HarnessGroupTracker()

  var writtenCounts: [String: Int] = [:]
  var truncatedSessionIds: Set<String> = []
  var removedSessionIds: Set<String> = []
  var lastLiveProgressById: [String: HarnessSessionLiveProgress] = [:]
  var recorderAttached: Bool
  var pendingClearClosure = false
  var isBatchingDB = false
  var shutdownTask: Task<Void, Never>?

  private var observers: [(id: UUID, handler: (HarnessHubEvent) -> Void)] = []

  init(metadata: Metadata, runtime: RuntimeDependencies, contextWorkspaceId: UUID? = nil) {
    self.conversationId = metadata.conversationId
    self.cwd = metadata.cwd
    self.workspaceId = metadata.workspaceId
    self.contextWorkspaceId = contextWorkspaceId ?? metadata.workspaceId
    self.workspaceRootPath = metadata.workspaceRootPath
    self.origin = metadata.origin
    self.title = metadata.title
    self.createdAt = HarnessConversationPersistence.storedInstant(metadata.createdAt)
    self.updatedAt = HarnessConversationPersistence.storedInstant(metadata.updatedAt)
    self.isMaterialized = metadata.isMaterialized
    self.recorderAttached = metadata.recorderAttached
    self.sessionSeq = metadata.sessionSeq
    self.approvalPolicy = metadata.approvalPolicy
    self.owner = runtime.owner
    self.processRecorder = runtime.processRecorder
    self.adapterLauncher = runtime.adapterLauncher
    self.contextProvider = runtime.contextProvider
    self.store = runtime.store
    self.relayBinaryPath = runtime.relayBinaryPath
    self.processTiming = runtime.processTiming
    self.cancelGrace = runtime.cancelGrace
    self.onModelChoiceUpdated = runtime.onModelChoiceUpdated
    self.onFatal = runtime.onFatal
    self.onUsageSignal = runtime.onUsageSignal
  }

  var rootSession: HarnessSession { sessionList[0] }
  var inquiries: [HarnessInquiry] { inquiryQueue.items }
  var currentInquiry: HarnessInquiry? { inquiryQueue.head }

  func entries(forSession id: String, applyingToolContents: Bool = false) -> [HarnessEntry] {
    guard let session = sessionById[id] else { return [] }
    let committed = session.transcript.committed
    return applyingToolContents ? HarnessTranscript.applyToolContents(committed) : committed
  }

  func pendingEntries(forSession id: String) -> [HarnessPendingEntry] {
    sessionById[id]?.transcript.pending ?? []
  }

  func modelChoice(forSession id: String = "s1") -> HarnessModelChoice? {
    sessionById[id]?.currentModelChoice
  }

  func activeGroups(forParent parentId: String) -> [HarnessGroupTracker.GroupSnapshot] {
    groupTracker.activeGroups(forParent: parentId)
  }

  @discardableResult
  func addObserver(_ handler: @escaping (HarnessHubEvent) -> Void) -> UUID {
    let id = UUID()
    observers.append((id: id, handler: handler))
    return id
  }

  func removeObserver(_ id: UUID) {
    observers.removeAll { $0.id == id }
  }

  func markConnectionEstablished() {
    hasEstablishedConnection = true
  }

  func consumeUnreadCompletion() {
    setUnreadCompletion(false)
  }

  func updateTitle(_ newTitle: String) {
    guard !closing else { return }
    let sanitized = HarnessTextSanitizer.sanitizeTitle(newTitle)
    guard sanitized != title else { return }
    title = sanitized
    updatedAt = HarnessConversationPersistence.storedInstant(Date())
    flushDatabaseIfReady()
    notify(.titleChanged(title))
  }

  func clearTitle(derivedFrom shown: String) {
    guard title == HarnessMessages.conversationTitle(from: shown) else { return }
    title = ""
  }

  func answer(inquiryId: String, with answer: HarnessInquiryAnswer) throws {
    guard !closing else { throw HarnessHubError.hubClosed }
    try inquiryQueue.answer(id: inquiryId, with: answer)
    notify(.inquiriesChanged)
    notify(.sessionsChanged)
  }

  func registerSession(_ session: HarnessSession) {
    sessionList.append(session)
    sessionById[session.id] = session
  }

  func allocateSessionSeq() -> Int {
    sessionSeq += 1
    return sessionSeq
  }

  func setUnreadCompletion(_ value: Bool) {
    guard hasUnreadCompletion != value else { return }
    hasUnreadCompletion = value
    notify(.unreadCompletionChanged(value))
  }

  func notify(_ event: HarnessHubEvent) {
    if case .sessionsChanged = event {
      syncLiveProgressBaseline()
    } else if case .inquiriesChanged = event {
      syncLiveProgressBaseline()
    }
    for observer in observers {
      observer.handler(event)
    }
  }
}

extension HarnessHub {
  var hasActiveRecoveryWaitOrExhaustedBanner: Bool {
    rootExhaustedStopBanner != nil || sessionList.contains { $0.recoveryWait != nil }
  }

  func verifiedModelChoice(for kind: HarnessAgentKind, validFor source: HarnessProbeSource? = nil)
    -> HarnessModelChoice?
  {
    guard let choice = verifiedModelChoices[kind], hasActiveRecoveryWaitOrExhaustedBanner else {
      return nil
    }
    if let source, !choice.source.hasSameTarget(as: source) { return nil }
    return choice.choice
  }

  func pruneVerifiedModelChoicesIfInactive() {
    guard !verifiedModelChoices.isEmpty, !hasActiveRecoveryWaitOrExhaustedBanner else { return }
    let hadClaude = verifiedModelChoices[.claude] != nil
    verifiedModelChoices.removeAll()
    if hadClaude { onQuotaModelHintsSourceChanged?() }
  }

  func clearVerifiedModelChoice(
    for kind: HarnessAgentKind, matching source: HarnessProbeSource? = nil
  ) {
    if let source, verifiedModelChoices[kind]?.source.hasSameTarget(as: source) != true { return }
    verifiedModelChoices.removeValue(forKey: kind)
  }

  func expireVerifiedModelChoice(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope
  ) {
    guard let entry = verifiedModelChoices[kind] else { return }
    var validity = HarnessCacheValidityScope.all
    validity.expire(for: scope, customAdapterCommand: entry.source.customAdapterCommand)
    if !validity.contains(contextWorkspaceId) { verifiedModelChoices.removeValue(forKey: kind) }
  }

  func invalidateAdapterConfiguration(for kind: HarnessAgentKind) {
    adapterConfigurationGenerations[kind, default: 0] &+= 1
    clearVerifiedModelChoice(for: kind)
    for session in sessionList where session.recoveryWait?.activeVerifyKind == kind {
      session.recoveryWait?.activeVerifyCanceller?()
    }
  }

  func recordModelChoice(
    _ choice: HarnessModelChoice?, from source: HarnessProbeSource,
    validity: HarnessCacheValidityScope = .all,
    isRecoveryVerification: Bool = false
  ) {
    guard !closing, let choice else { return }
    let kind = source.kind
    guard !choice.options.isEmpty else {
      if kind == .claude { onQuotaModelHintsSourceChanged?() }
      return
    }
    if isRecoveryVerification {
      if hasActiveRecoveryWaitOrExhaustedBanner, validity.contains(contextWorkspaceId) {
        verifiedModelChoices[kind] = VerifiedModelChoice(choice: choice, source: source)
      }
    } else {
      modelChoiceObservationSeqByKind[kind] = nextModelChoiceObservationSeq?()
      clearVerifiedModelChoice(for: kind, matching: source)
    }
    guard !validity.isEmpty else {
      if kind == .claude { onQuotaModelHintsSourceChanged?() }
      return
    }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else {
      if kind == .claude { onQuotaModelHintsSourceChanged?() }
      return
    }
    onSessionModelChoiceRecorded?(source, choice, validity)
    onModelChoiceUpdated?(source, choice)
  }
}

extension HarnessHub {
  func onSessionCommitted(_ session: HarnessSession, entries: [HarnessEntry]) {
    guard !closing else { return }
    let didChangeTitle = materializeIfFirstRootDelivery(session: session, entries: entries)
    updatedAt = HarnessConversationPersistence.storedInstant(Date())
    flushDatabaseIfReady()
    if didChangeTitle { notify(.titleChanged(title)) }
    notify(.entriesAppended(sessionId: session.id, entries: entries))
  }

  func withDatabaseBatch<T>(_ body: () throws -> T) rethrows -> T {
    let wasBatching = isBatchingDB
    isBatchingDB = true
    defer {
      isBatchingDB = wasBatching
      if !wasBatching { flushDatabaseIfReady() }
    }
    return try body()
  }

  func flushDatabaseIfReady(isFinal: Bool = false) {
    guard !isBatchingDB, recorderAttached, isMaterialized, let store else { return }
    let now = HarnessConversationPersistence.storedInstant(Date())
    updatedAt = now
    var syncItems: [HarnessConversationStore.SessionSyncItem] = []
    for session in sessionList {
      guard let agentSessionId = session.agentSessionId, !agentSessionId.isEmpty else { continue }
      let written = writtenCounts[session.id] ?? 0
      let committed = session.transcript.committed
      let newEntries = written < committed.count ? Array(committed[written...]) : []
      syncItems.append(
        HarnessConversationStore.SessionSyncItem(
          id: session.id,
          seq: session.seq,
          kind: session.kind,
          parentId: session.parentId,
          agent: session.agent,
          agentSource: session.agentSource,
          model: session.currentModel,
          effort: session.desiredEffort,
          agentSessionId: agentSessionId,
          autoFallbackDisabled: session.autoFallbackDisabled,
          startSeq: written,
          discardsFollowingEntries: truncatedSessionIds.contains(session.id),
          newEntries: newEntries
        )
      )
    }
    guard !syncItems.isEmpty else { return }
    let batch = HarnessConversationStore.ConversationSyncBatch(
      conversationId: conversationId,
      cwd: cwd,
      workspaceId: workspaceId,
      workspaceRootPath: workspaceRootPath,
      title: title,
      createdAt: createdAt,
      updatedAt: now,
      clearClosure: pendingClearClosure,
      approvalPolicy: approvalPolicy,
      origin: origin,
      nextTurnModel: nextTurnModel,
      sessions: syncItems,
      removedSessionIds: removedSessionIds
    )
    if store.syncConversation(batch, isFinal: isFinal) {
      pendingClearClosure = false
      truncatedSessionIds = []
      removedSessionIds = []
      for item in syncItems {
        writtenCounts[item.id] = item.startSeq + item.newEntries.count
      }
    }
  }
}

extension HarnessHub {
  fileprivate func materializeIfFirstRootDelivery(
    session: HarnessSession, entries: [HarnessEntry]
  ) -> Bool {
    guard session.isRoot, !isMaterialized || title.isEmpty else { return false }
    for entry in entries {
      guard case .delivered(let items, _) = entry else { continue }
      if let first = items.first(where: \.kind.isUserInput) {
        isMaterialized = true
        if title.isEmpty {
          let derived = HarnessMessages.conversationTitle(from: first.shown)
          if derived != title {
            title = derived
            return true
          }
        }
        return false
      }
    }
    return false
  }
}
