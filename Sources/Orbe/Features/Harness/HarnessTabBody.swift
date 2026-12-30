import Foundation

final class HarnessTabBody {
  typealias Rebind = @MainActor (HarnessTabBody) -> Void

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
      if draftConfig == nil || connectFailure == nil { failedFirstInput = nil }
      markBodyChanged()
    }
  }
  private(set) var conversationTitle: String?
  private(set) var isClosed = false
  private(set) var pendingFirstInput: HarnessHumanInput? {
    didSet { if pendingFirstInput != oldValue { markBodyChanged() } }
  }
  private(set) var failedFirstInput: HarnessHumanInput?
  var projectedStatus: TabAgentStatus?
  var pendingFocusInquirySessionId: String?

  private var rebind: Rebind?
  private weak var observedHub: HarnessHub?
  private var observerId: UUID?
  private var connectTaskToken: UInt64 = 0
  private var isConsumingDone = false
  private var suppressBodyChangeCount = 0
  private var hasDeferredBodyChange = false
  private var deferredRecoveredUnsentFirstInput: HarnessHumanInput?
  var suppressProjectionCount = 0
  var hasDeferredProjectionRecompute = false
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

  var isDormant: Bool {
    if case .dormant = binding { return true }
    return false
  }

  var isConnecting: Bool { activeConnectTask != nil }
  var connectingStartedAt: Date? { activeConnectTask?.startedAt }
  var connectingTarget: HarnessConnectTarget? { activeConnectTask?.connectingTarget }
  var resumeTask: Task<Void, Never>? { activeConnectTask?.task }

  init(
    conversationId: UUID,
    origin: HarnessConversationOrigin = .manual,
    cwd: String,
    binding: HarnessTabBinding,
    storageScope: HarnessConversationScope? = nil,
    conversationTitle: String? = nil,
    rebind: Rebind? = nil
  ) {
    self.conversationId = conversationId
    self.origin = origin
    self.storageScope = storageScope ?? .conversation(conversationId)
    self.cwd = cwd
    self.binding = binding
    if case .dormant = binding { pendingDraftRestoration = [.stash, .composer] }
    self.conversationTitle = Self.normalizeTitle(conversationTitle)
    self.rebind = rebind
  }

  deinit {
    MainActor.assumeIsolated { detachForClose() }
  }

  func closureTitle(explicitTitle: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(explicitTitle)
      ?? HarnessTextSanitizer.sanitizeOptionalTitle(conversationTitle)
  }

  func setPendingFirstInput(_ input: HarnessHumanInput) {
    let isBlank = input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    pendingFirstInput = isBlank ? nil : input
  }

  func takePendingFirstInput() -> HarnessHumanInput? {
    defer { pendingFirstInput = nil }
    return pendingFirstInput
  }

  func materialize() {
    guard !isClosed, case .dormant = binding, let action = rebind else { return }
    rebind = nil
    MainActor.assumeIsolated { action(self) }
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
  func failSavedConnectImmediately(
    _ saved: HarnessSavedConversation, failure: HarnessConnectFailure
  ) {
    guard !isClosed else { return }
    batchProjection {
      batchBodyChange {
        resetConnectionLocked()
        applySavedConversation(saved, failure: failure)
      }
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
    guard case .live(let hub) = binding, projectedStatus?.state == "done" else { return }
    isConsumingDone = true
    defer { isConsumingDone = false }
    hub.consumeUnreadCompletion()
  }

  @MainActor
  func syncConversationTitle(_ raw: String?) {
    let normalized = Self.normalizeTitle(raw)
    guard normalized != conversationTitle else { return }
    conversationTitle = normalized
    onEvent?(.title(normalized ?? ""))
  }

  @MainActor
  func detachForClose() {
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
  }

  @MainActor
  private func handleHubEvent(_ event: HarnessHubEvent) {
    switch event {
    case .sessionsChanged, .inquiriesChanged, .unreadCompletionChanged:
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
      if let onChange {
        onChange(.hubEvent(event))
      } else {
        stash.add(undelivered: deliveries)
      }
    case .entriesAppended, .pendingChanged, .liveProgressChanged, .contextUsageChanged:
      onChange?(.hubEvent(event))
    }
  }

  func batchBodyChange(_ work: () -> Void) {
    suppressBodyChangeCount += 1
    defer {
      suppressBodyChangeCount -= 1
      if suppressBodyChangeCount == 0,
        hasDeferredBodyChange || deferredRecoveredUnsentFirstInput != nil
      {
        hasDeferredBodyChange = false
        let recovered = deferredRecoveredUnsentFirstInput
        deferredRecoveredUnsentFirstInput = nil
        onChange?(.bodyChanged(recoveredUnsentFirstInput: recovered))
      }
    }
    work()
  }

  private func markBodyChanged() {
    if suppressBodyChangeCount > 0 {
      hasDeferredBodyChange = true
    } else {
      onChange?(.bodyChanged())
    }
  }

  @MainActor
  private func removeCurrentObserver() {
    if let id = observerId {
      observedHub?.removeObserver(id)
    }
    observerId = nil
    observedHub = nil
  }

  private static func normalizeTitle(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty else { return nil }
    return raw
  }
}

extension HarnessTabBody {
  @MainActor
  func isCurrentConnectTask(token: UInt64) -> Bool {
    activeConnectTask?.token == token
  }

  @MainActor
  func beginConnectTask(
    initialBinding: HarnessTabBinding? = nil,
    connectingTarget: HarnessConnectTarget? = nil,
    pendingFirstInput: HarnessHumanInput? = nil,
    make: (UInt64) -> Task<Void, Never>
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
    token: UInt64,
    binding failureBinding: HarnessTabBinding,
    recoverUnsentFirstInput: Bool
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
  func finishConnectTask(token: UInt64) {
    guard isCurrentConnectTask(token: token) else { return }
    batchProjection {
      batchBodyChange {
        activeConnectTask = nil
        if case .fresh = binding { recoverPendingFirstInputLocked() }
      }
      recomputeProjection()
    }
  }

  @MainActor
  func cancelResumeTask() {
    batchProjection {
      batchBodyChange {
        cancelActiveConnectTaskLocked()
        _ = takePendingFirstInput()
      }
      recomputeProjection()
    }
  }

  func resetConnectionLocked() {
    rebind = nil
    cancelActiveConnectTaskLocked()
  }

  func cancelActiveConnectTaskLocked() {
    connectTaskToken &+= 1
    activeConnectTask?.task.cancel()
    activeConnectTask = nil
  }

  @MainActor
  @discardableResult
  func recoverPendingFirstInputLocked() -> HarnessHumanInput? {
    guard let unsent = takePendingFirstInput() else { return nil }
    if onChange == nil, unsent.origin == .composer {
      return stash.add(unsent.text).map(HarnessHumanInput.stash)
    }
    deferredRecoveredUnsentFirstInput = unsent
    return unsent
  }

  @MainActor
  func applyConnectFailureLocked(
    binding failureBinding: HarnessTabBinding,
    recoverUnsentFirstInput: Bool
  ) {
    let recovered = recoverUnsentFirstInput ? recoverPendingFirstInputLocked() : nil
    binding = failureBinding
    if let recovered, draftConfig != nil, connectFailure != nil { failedFirstInput = recovered }
  }
}
