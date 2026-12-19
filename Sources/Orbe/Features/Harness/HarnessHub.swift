import Foundation

/// 1 会話の全セッション・問い合わせ待ち行列・組トラッカー・未読完了フラグ・DB 増分同期を統括する。
@MainActor
final class HarnessHub: HarnessSessionHost {
  nonisolated static let defaultCancelGrace: TimeInterval = 0.5

  struct Metadata {
    let conversationId: String
    let cwd: String
    let workspaceId: UUID
    let workspaceRootPath: String
    let title: String
    let createdAt: Date
    let updatedAt: Date
    let isMaterialized: Bool
    let recorderAttached: Bool
    let sessionSeq: Int
    let approvalPolicy: HarnessApprovalPolicy
  }

  struct RuntimeDependencies {
    let adapterLauncher: HarnessAdapterLauncher
    let contextProvider: HarnessContextProvider
    let store: HarnessConversationStore?
    let relayBinaryPath: String?
    let processTiming: HarnessProcess.Timing
    let cancelGrace: TimeInterval
    let onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
    let onFatal: ((String) -> Void)?
    let onUsageSignal: ((HarnessUsageSignal) -> Void)?
  }

  let conversationId: String
  let cwd: String
  let workspaceId: UUID
  let workspaceRootPath: String
  let adapterLauncher: HarnessAdapterLauncher
  let contextProvider: HarnessContextProvider
  let store: HarnessConversationStore?
  let relayBinaryPath: String?
  let processTiming: HarnessProcess.Timing
  let cancelGrace: TimeInterval
  let createdAt: Date

  var onModelChoiceUpdated: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
  var onFatal: ((String) -> Void)?
  var onUsageSignal: ((HarnessUsageSignal) -> Void)?
  var onFatalShutdownStarted: ((Task<Void, Never>) -> Void)?
  /// `agy` の警告文言を受けたターンの利用枠裏取り口（会話レジストリが結線する）。
  var agyQuotaVerifier: (@MainActor (String?) async -> HarnessAgyExhaustionVerification)?
  /// `ListModels` の応答生成口（会話レジストリが呼び出し元 workspace の設定で結線する）。
  var listModelsProvider: (@MainActor (HarnessListModelsInput) async throws -> String)?
  /// 役割あり子の新規起動で優先順と判定材料を引く口（会話レジストリが呼び出し元 workspace で結線する）。
  var fallbackLaunchContextProvider: (@MainActor () -> HarnessFallbackLaunchContext?)?
  /// 手動のモデル切替・親ハンドオフの成功を直近手動選択として記録する口（`model == nil` は CLI 既定）。
  var onManualModelSelection: (@MainActor (HarnessAgentKind, String?) -> Void)?
  var now: () -> Date = { Date() }
  var monotonicNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

  private(set) var title: String
  private(set) var updatedAt: Date
  var approvalPolicy: HarnessApprovalPolicy
  var approvalPolicyRevision: UInt64 = 0
  var approvalPolicySwitchTarget: HarnessApprovalPolicy?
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
  var lastLiveProgressById: [String: HarnessSessionLiveProgress] = [:]
  var recorderAttached: Bool
  var pendingClearClosure = false
  var isBatchingDB = false
  var shutdownTask: Task<Void, Never>?

  private var observers: [(id: UUID, handler: (HarnessHubEvent) -> Void)] = []

  init(metadata: Metadata, runtime: RuntimeDependencies) {
    self.conversationId = metadata.conversationId
    self.cwd = metadata.cwd
    self.workspaceId = metadata.workspaceId
    self.workspaceRootPath = metadata.workspaceRootPath
    self.title = metadata.title
    self.createdAt = HarnessConversationPersistence.storedInstant(metadata.createdAt)
    self.updatedAt = HarnessConversationPersistence.storedInstant(metadata.updatedAt)
    self.isMaterialized = metadata.isMaterialized
    self.recorderAttached = metadata.recorderAttached
    self.sessionSeq = metadata.sessionSeq
    self.approvalPolicy = metadata.approvalPolicy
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

  var sessions: [HarnessSessionSnapshot] {
    sessionList.map { session in
      session.snapshot(hasPermission: inquiryQueue.hasPermission(forSession: session.id))
    }
  }

  func sessionSnapshot(id: String) -> HarnessSessionSnapshot? {
    guard let session = sessionById[id] else { return nil }
    return session.snapshot(hasPermission: inquiryQueue.hasPermission(forSession: id))
  }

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

  func submitHuman(_ text: String) {
    guard !closing else { return }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    store?.appendInputHistory(cwd: cwd, text: text)

    if let slash = Self.parseSlashCommand(trimmed) {
      if slash.command == "model" {
        handleSlashModel(argument: slash.argument)
        return
      }
      if HarnessCatalogIdentifier.isValidSkillName(slash.command),
        case .available(let skill) = contextProvider.resolveSkill(
          name: slash.command,
          callerRole: nil
        )
      {
        let delivery = HarnessMessages.humanSkill(shown: text, skill: skill, args: slash.argument)
        rootSession.enqueue(delivery: delivery, answers: nil, startsTurn: true)
        notify(.sessionsChanged)
        return
      }
    }

    rootSession.enqueue(
      delivery: HarnessMessages.humanMessage(text),
      answers: nil,
      startsTurn: true
    )
    notify(.sessionsChanged)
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

  func recordModelChoice(_ choice: HarnessModelChoice?, for kind: HarnessAgentKind) {
    guard !closing, let choice else { return }
    guard store?.updateModelCache(kind: kind, choice: choice) != false else { return }
    onModelChoiceUpdated?(kind, choice)
  }

  func onRootStartingInboxEnqueued() {
    setUnreadCompletion(false)
  }

  func onSessionCommitted(_ session: HarnessSession, entries: [HarnessEntry]) {
    guard !closing else { return }
    let didChangeTitle = materializeIfFirstRootDelivery(session: session, entries: entries)
    updatedAt = HarnessConversationPersistence.storedInstant(Date())
    flushDatabaseIfReady()
    if didChangeTitle { notify(.titleChanged(title)) }
    notify(.entriesAppended(sessionId: session.id, entries: entries))
  }

  func onSessionPendingChanged(_ session: HarnessSession, emitsLiveProgress: Bool) {
    guard !closing else { return }
    if emitsLiveProgress {
      emitLiveProgressIfChanged(for: session)
    }
    notify(.pendingChanged(sessionId: session.id))
  }

  func onSessionStateChanged(_ session: HarnessSession) {
    guard !closing else { return }
    notify(.sessionsChanged)
  }

  func onSessionConnected(_ session: HarnessSession, modelChoice: HarnessModelChoice?) {
    guard !closing else { return }
    recordModelChoice(modelChoice, for: session.kind)
    flushDatabaseIfReady()
  }

  func onSessionConfigUpdated(_ session: HarnessSession, modelChoice: HarnessModelChoice?) {
    guard !closing else { return }
    recordModelChoice(modelChoice, for: session.kind)
    flushDatabaseIfReady()
    notify(.sessionsChanged)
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

  func flushDatabaseIfReady() {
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
          role: session.role,
          roleSource: session.roleSource,
          model: session.currentModel,
          agentSessionId: agentSessionId,
          startSeq: written,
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
      sessions: syncItems
    )
    if store.syncConversation(batch) {
      pendingClearClosure = false
      for item in syncItems {
        writtenCounts[item.id] = item.startSeq + item.newEntries.count
      }
    }
  }
}

extension HarnessHub {
  fileprivate func handleSlashModel(argument: String?) {
    if let argument, !argument.isEmpty {
      Task { @MainActor [weak self] in _ = await self?.setModel(argument, origin: .manual) }
      return
    }
    let choice = rootSession.currentModelChoice
    rootSession.appendCommitted(
      .model(
        HarnessModelEntry(
          result: .listed,
          requested: nil,
          current: rootSession.currentModel ?? choice?.currentValue,
          options: choice?.options ?? [],
          error: nil
        )
      )
    )
    notify(.sessionsChanged)
  }
  fileprivate func materializeIfFirstRootDelivery(
    session: HarnessSession, entries: [HarnessEntry]
  ) -> Bool {
    guard !isMaterialized, session.isRoot else { return false }
    for entry in entries {
      guard case .delivered(let items) = entry else { continue }
      if let first = items.first(where: { $0.kind == .human || $0.kind == .skill }) {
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

  private struct SlashCommand {
    let command: String
    let argument: String?
  }

  private static func parseSlashCommand(_ text: String) -> SlashCommand? {
    guard text.hasPrefix("/") else { return nil }
    let body = text.dropFirst()
    guard let first = body.first, !first.isWhitespace else { return nil }
    if let spaceIndex = body.firstIndex(where: \.isWhitespace) {
      let command = String(body[..<spaceIndex])
      let rest = body[spaceIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
      return SlashCommand(command: command, argument: rest.isEmpty ? nil : rest)
    }
    return SlashCommand(command: String(body), argument: nil)
  }
}
