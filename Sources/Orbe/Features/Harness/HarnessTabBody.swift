import Foundation

final class HarnessTabBody {
  typealias Rebind = @MainActor () -> Void

  private struct ActiveConnectTask {
    let token: UInt64
    let startedAt: Date
    let connectingTarget: HarnessConnectTarget?
    let task: Task<Void, Never>
  }

  let conversationId: UUID
  let origin: HarnessConversationOrigin
  var storageScope: HarnessConversationScope
  var pendingDraftRestoration: Set<DraftField> = []
  private(set) var cwd: String {
    didSet { if cwd != oldValue { markBodyChanged() } }
  }
  let stash = HarnessStash()
  var binding: HarnessTabBinding {
    didSet {
      let isFresh = draftConfig != nil
      if !isFresh { hasUnreadConnectFailure = false }
      if !isFresh || connectFailure == nil {
        failedFirstInput = nil
        connectFailureStateChangedAt = nil
        hasUnprojectedConnectFailure = false
      }
      markBodyChanged()
    }
  }
  private(set) var conversationTitle: String?
  private(set) var rootKind: HarnessAgentKind?
  private(set) var isClosed = false
  var pendingFirstInput: HarnessHumanInput? {
    didSet { if pendingFirstInput != oldValue { markBodyChanged() } }
  }
  private(set) var failedFirstInput: HarnessHumanInput?
  private(set) var hasUnreadConnectFailure = false
  private(set) var connectFailureStateChangedAt: Date?
  var hasUnprojectedConnectFailure = false
  var autoResendsFirstInput = true
  var projectedStatus: TabAgentStatus?
  var pendingFocusInquirySessionId: String?

  private var rebind: Rebind?
  private weak var observedHub: HarnessHub?
  private var observerId: UUID?
  private var connectTaskToken: UInt64 = 0
  private var isConsumingDone = false
  private var suppressBodyChangeCount = 0
  private var hasDeferredBodyChange = false
  var suppressProjectionCount = 0
  var hasDeferredProjectionRecompute = false
  var hasDeferredConnectionChanged = false
  var hasDeferredAgentChanged = false
  var deferredPreserveTimestampOnDoneToIdle = false
  private var activeConnectTask: ActiveConnectTask? {
    didSet {
      if (oldValue != nil) != (activeConnectTask != nil) {
        markBodyChanged()
      }
    }
  }
  var now: () -> Date = { Date() }

  var onEvent: ((TabEvent) -> Void)?
  var onFocusInquiry: ((String) -> Void)?
  var onChange: ((Change) -> Void)?
  var isUsedByJobRun: () -> Bool = { false }
  var isBeingEdited: (HarnessHumanInput) -> Bool = { _ in false }
  var acceptUndelivered: ([HarnessDelivery]) -> Bool = { _ in false }
  var acceptUnsentFirstInput: (String) -> Bool = { _ in false }
  var acceptUnsentRewind: (HarnessRewindSubmission, HarnessRewindFailure) -> Bool = { _, _ in
    false
  }
  var rewind: HarnessTabRewind?

  var isConnecting: Bool { activeConnectTask != nil }
  var connectingStartedAt: Date? { activeConnectTask?.startedAt }
  var connectingTarget: HarnessConnectTarget? { activeConnectTask?.connectingTarget }
  var resumeTask: Task<Void, Never>? { activeConnectTask?.task }

  init(
    conversationId: UUID, origin: HarnessConversationOrigin = .manual, cwd: String,
    binding: HarnessTabBinding, storageScope: HarnessConversationScope? = nil,
    conversationTitle: String? = nil, rootKind: HarnessAgentKind? = nil, rebind: Rebind? = nil
  ) {
    self.conversationId = conversationId
    self.origin = origin
    self.storageScope = storageScope ?? .conversation(conversationId)
    self.cwd = cwd
    self.binding = binding
    if case .dormant = binding { pendingDraftRestoration = [.stash, .composer] }
    self.conversationTitle = Self.normalizeTitle(conversationTitle)
    self.rootKind = rootKind
    self.rebind = rebind
    syncRootKind()
  }

  deinit {
    MainActor.assumeIsolated { detachForClose() }
  }

  func materialize() {
    guard !isClosed, case .dormant = binding, let action = rebind else { return }
    rebind = nil
    MainActor.assumeIsolated { action() }
  }

  @MainActor
  func applySavedConversation(
    _ saved: HarnessSavedConversation,
    failure: HarnessConnectFailure? = nil
  ) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        rebind = nil
        removeCurrentObserver()
        binding = .saved(saved, failure: failure)
        syncConversationTitle(saved.title)
        if saved.cwd != cwd {
          cwd = saved.cwd
          onEvent?(.cwdSynced)
        }
      }
      recomputeProjection()
    }
  }

  @MainActor
  func attachHub(_ hub: HarnessHub) {
    guard !isClosed, hub.conversationId == conversationId.uuidString else { return }
    batchProjection {
      batchBodyChange {
        cancelActiveConnectTaskLocked()
        attachLiveHubInsideBatch(hub)
      }
      recomputeProjection()
    }
  }

  @MainActor
  private func attachLiveHubInsideBatch(_ hub: HarnessHub) {
    rebind = nil
    removeCurrentObserver()
    binding = .live(hub)
    syncConversationTitle(hub.title)
    if let firstInput = takePendingFirstInput() {
      if let seq = firstInput.stashSeq { stash.remove(seq: seq) }
      hub.submitHuman(firstInput.text)
    }
    observedHub = hub
    observerId = hub.addObserver { [weak self] event in
      MainActor.assumeIsolated {
        self?.handleHubEvent(event)
      }
    }
  }

  @MainActor
  func consumeDoneState() {
    guard !isClosed, projectedStatus?.state == "done" else { return }
    switch binding {
    case .live(let hub):
      isConsumingDone = true
      defer { isConsumingDone = false }
      hub.consumeUnreadCompletion()
    case .fresh:
      clearUnreadConnectFailure()
    case .dormant, .saved, .awaitingJob, .failed, .unavailable:
      break
    }
  }

  @MainActor
  func clearUnreadConnectFailure() {
    guard hasUnreadConnectFailure else { return }
    hasUnreadConnectFailure = false
    hasUnprojectedConnectFailure = false
    recomputeProjection()
  }

  @MainActor
  func syncConversationTitle(_ raw: String?) {
    let normalized = Self.normalizeTitle(raw)
    guard normalized != conversationTitle else { return }
    conversationTitle = normalized
    onEvent?(.titleChanged)
  }

  @MainActor
  func detachForClose() {
    settleRewind()
    onEvent = nil
    onChange = nil
    onFocusInquiry = nil
    stash.onChange = nil
    stash.moveFromComposer = nil
    isClosed = true
    rebind = nil
    if case .failed(let reason, let snapshot) = binding, snapshot != nil {
      binding = .failed(reason, snapshot: nil)
    }
    cancelResumeTask()
    removeCurrentObserver()
    pendingFocusInquirySessionId = nil
    projectedStatus = nil
    connectFailureStateChangedAt = nil
    hasUnprojectedConnectFailure = false
    hasDeferredConnectionChanged = false
    hasDeferredAgentChanged = false
  }

  @MainActor
  private func handleHubEvent(_ event: HarnessHubEvent) {
    switch event {
    case .sessionsChanged, .inquiriesChanged, .unreadCompletionChanged:
      syncRootKind()
      recomputeProjection(preserveTimestampOnDoneToIdle: isConsumingDone)
      onChange?(.hubEvent(event))
    case .titleChanged(let next):
      syncConversationTitle(next)
      onChange?(.hubEvent(event))
    case .fatal(let reason):
      let snapshot = observedHub.map(Self.makeFatalSnapshot(from:))
      batchProjection {
        batchBodyChange {
          removeCurrentObserver()
          binding = .failed(
            HarnessTextSanitizer.sanitizeErrorMessage(
              reason, fallback: "ACP プロセスが終了しました。"),
            snapshot: snapshot)
        }
        recomputeProjection()
      }
    case .recoveredInput(let deliveries):
      if !acceptUndelivered(deliveries) { stash.add(undelivered: deliveries) }
    case .entriesAppended, .historyTruncated, .pendingChanged, .liveProgressChanged,
      .contextUsageChanged:
      onChange?(.hubEvent(event))
    }
  }

  func batchBodyChange(_ work: () -> Void) {
    suppressBodyChangeCount += 1
    defer {
      suppressBodyChangeCount -= 1
      if suppressBodyChangeCount == 0, hasDeferredBodyChange {
        hasDeferredBodyChange = false
        notifyBodyChanged()
      }
    }
    work()
  }

  private func markBodyChanged() {
    if suppressBodyChangeCount > 0 {
      hasDeferredBodyChange = true
    } else {
      notifyBodyChanged()
    }
  }

  private func notifyBodyChanged() {
    syncRootKind()
    onChange?(.bodyChanged)
    if suppressProjectionCount > 0 {
      hasDeferredConnectionChanged = true
    } else {
      onEvent?(.connectionChanged)
    }
  }

  private func syncRootKind() {
    let latest = latestRootKind
    guard latest != rootKind else { return }
    rootKind = latest
    if suppressProjectionCount > 0 {
      hasDeferredAgentChanged = true
    } else {
      onEvent?(.agentChanged)
    }
  }

  @MainActor
  private func removeCurrentObserver() {
    if let id = observerId { observedHub?.removeObserver(id) }
    observerId = nil
    observedHub = nil
  }

  private static func normalizeTitle(_ raw: String?) -> String? {
    raw.flatMap { $0.isEmpty ? nil : $0 }
  }
}

extension HarnessTabBody {
  @MainActor
  func isCurrentConnectTask(token: UInt64) -> Bool { activeConnectTask?.token == token }

  @MainActor
  func beginConnectTask(
    initialBinding: HarnessTabBinding? = nil, connectingTarget: HarnessConnectTarget? = nil,
    pendingFirstInput: HarnessHumanInput? = nil, make: (UInt64) -> Task<Void, Never>
  ) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        connectTaskToken &+= 1
        if let pendingFirstInput { setPendingFirstInput(pendingFirstInput) }
        if let initialBinding { binding = initialBinding }
        let token = connectTaskToken
        activeConnectTask = ActiveConnectTask(
          token: token, startedAt: now(), connectingTarget: connectingTarget, task: make(token))
      }
      recomputeProjection()
    }
  }

  @MainActor
  @discardableResult
  func completeConnectTask(token: UInt64, attaching hub: HarnessHub) -> Bool {
    guard !isClosed, isCurrentConnectTask(token: token),
      hub.conversationId == conversationId.uuidString
    else { return false }
    batchProjection {
      batchBodyChange {
        activeConnectTask = nil
        attachLiveHubInsideBatch(hub)
      }
      recomputeProjection()
    }
    return true
  }

  @MainActor
  func failConnectTask(
    token: UInt64, binding failureBinding: HarnessTabBinding, recoverUnsentFirstInput: Bool
  ) {
    guard !isClosed, isCurrentConnectTask(token: token) else { return }
    batchProjection {
      batchBodyChange {
        activeConnectTask = nil
        applyConnectFailureLocked(
          binding: failureBinding, recoverUnsentFirstInput: recoverUnsentFirstInput)
      }
      recomputeProjection()
    }
  }

  @MainActor
  func applyConnectFailureLocked(
    binding failureBinding: HarnessTabBinding, recoverUnsentFirstInput: Bool
  ) {
    let hadPendingFirstInput = pendingFirstInput != nil
    let recovered = recoverUnsentFirstInput ? recoverPendingFirstInputLocked() : nil
    _ = takePendingFirstInput()
    binding = failureBinding
    guard case .fresh(_, _, let failure) = failureBinding else { return }
    hasUnreadConnectFailure =
      storageScope != .home && recoverUnsentFirstInput && hadPendingFirstInput
    connectFailureStateChangedAt = hasUnreadConnectFailure ? now() : nil
    hasUnprojectedConnectFailure = hasUnreadConnectFailure
    failedFirstInput = failure == nil ? nil : recovered
  }

  @MainActor
  func finishConnectTask(token: UInt64) {
    guard isCurrentConnectTask(token: token) else { return }
    batchProjection {
      batchBodyChange {
        activeConnectTask = nil
        hasUnreadConnectFailure = false
        connectFailureStateChangedAt = nil
        hasUnprojectedConnectFailure = false
        if case .fresh = binding { recoverPendingFirstInputLocked() }
        _ = takePendingFirstInput()
      }
      recomputeProjection()
    }
  }

  func resetConnectionLocked() {
    rebind = nil
    hasUnreadConnectFailure = false
    connectFailureStateChangedAt = nil
    hasUnprojectedConnectFailure = false
    cancelActiveConnectTaskLocked()
  }

  private func cancelActiveConnectTaskLocked() {
    connectTaskToken &+= 1
    activeConnectTask?.task.cancel()
    activeConnectTask = nil
  }
}
