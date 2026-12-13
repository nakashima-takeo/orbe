import Foundation

/// ハーネスタブ固有の所有物（会話 ID・同期 cwd・ホストビュー・結合状態・ハブ購読・状態投影）。
final class HarnessTabBody {
  typealias Rebind = @MainActor (HarnessTabBody) -> Void

  enum Change {
    case bodyChanged
    case hubEvent(HarnessHubEvent)
  }

  struct ProjectionChange {
    let previousState: String?
    let current: TabAgentStatus?
  }

  let conversationId: UUID
  private(set) var cwd: String {
    didSet { if cwd != oldValue { markBodyChanged() } }
  }
  let hostView: HarnessTabHostView
  var binding: HarnessTabBinding {
    didSet { markBodyChanged() }
  }
  private(set) var conversationTitle: String? {
    didSet { if conversationTitle != oldValue { markBodyChanged() } }
  }
  private(set) var isClosed = false {
    didSet { if isClosed != oldValue { markBodyChanged() } }
  }
  private(set) var pendingFirstInput: String? {
    didSet { if pendingFirstInput != oldValue { markBodyChanged() } }
  }
  private(set) var projectedStatus: TabAgentStatus?
  private(set) var pendingFocusInquirySessionId: String?
  private(set) var lastFatalSnapshot: HarnessConversationSnapshot?

  private var rebind: Rebind?
  private weak var observedHub: HarnessHub?
  private var observerId: UUID?
  private var connectTaskToken: UInt64 = 0
  private var isConsumingDone = false
  private var suppressBodyChangeCount = 0
  private var hasDeferredBodyChange = false
  var resumeTask: Task<Void, Never>? {
    didSet {
      if (oldValue != nil) != (resumeTask != nil) {
        markBodyChanged()
      }
    }
  }
  var now: () -> Date = { Date() }

  var onTitleChange: (() -> Void)?
  var onCwdSync: (() -> Void)?
  var onProjectionChange: ((ProjectionChange) -> Void)?
  var onFocusInquiry: ((String) -> Void)?
  var onChange: ((Change) -> Void)?

  var isDormant: Bool {
    if case .dormant = binding { return true }
    return false
  }

  var isConnecting: Bool { resumeTask != nil }

  var connectFailure: HarnessConnectFailure? {
    switch binding {
    case .fresh(let failure), .saved(_, let failure):
      failure
    case .dormant, .live, .failed, .unavailable:
      nil
    }
  }

  init(
    conversationId: UUID,
    cwd: String,
    hostView: HarnessTabHostView,
    binding: HarnessTabBinding,
    conversationTitle: String? = nil,
    rebind: Rebind? = nil
  ) {
    self.conversationId = conversationId
    self.cwd = cwd
    self.hostView = hostView
    self.binding = binding
    self.conversationTitle = Self.normalizeTitle(conversationTitle)
    self.rebind = rebind
  }

  deinit {
    MainActor.assumeIsolated { detachForClose() }
  }

  /// 既知タイトルのみを返す（未選択・読込失敗閉鎖で cwd 派生名が DB 本来の `title` を潰さない）。
  func closureTitle(explicitTitle: String?) -> String? {
    HarnessTextSanitizer.sanitizeOptionalTitle(explicitTitle)
      ?? HarnessTextSanitizer.sanitizeOptionalTitle(conversationTitle)
  }

  func setPendingFirstInput(_ raw: String?) {
    guard let raw else {
      pendingFirstInput = nil
      return
    }
    pendingFirstInput = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : raw
  }

  func takePendingFirstInput() -> String? {
    defer { pendingFirstInput = nil }
    return pendingFirstInput
  }

  /// 永続復元（`.dormant`）タブの遅延 DB 再結合を 1 回だけ起動する。
  func materialize() {
    guard !isClosed, case .dormant = binding, let action = rebind else { return }
    rebind = nil
    MainActor.assumeIsolated { action(self) }
  }

  @MainActor
  func isCurrentConnectTask(token: UInt64) -> Bool {
    connectTaskToken == token
  }

  @MainActor
  func beginConnectTask(_ make: (UInt64) -> Task<Void, Never>) {
    batchBodyChange {
      rebind = nil
      cancelResumeTask()
      connectTaskToken &+= 1
      let token = connectTaskToken
      resumeTask = make(token)
    }
  }

  @MainActor
  func finishConnectTask(token: UInt64) {
    if connectTaskToken == token {
      resumeTask = nil
    }
  }

  @MainActor
  func applySavedConversation(
    _ saved: HarnessSavedConversation,
    failure: HarnessConnectFailure? = nil
  ) {
    guard !isClosed else { return }
    batchBodyChange {
      rebind = nil
      lastFatalSnapshot = nil
      binding = .saved(saved, failure: failure)
      syncConversationTitle(saved.title)
      if saved.cwd != cwd {
        cwd = saved.cwd
        onCwdSync?()
      }
    }
  }

  @MainActor
  func attachHub(_ hub: HarnessHub) {
    guard !isClosed, hub.conversationId == conversationId.uuidString else { return }
    var firstInput: String?
    batchBodyChange {
      rebind = nil
      lastFatalSnapshot = nil
      removeCurrentObserver()
      binding = .live(hub)
      syncConversationTitle(hub.title)
      observedHub = hub
      observerId = hub.addObserver { [weak self] event in
        MainActor.assumeIsolated {
          self?.handleHubEvent(event)
        }
      }
      firstInput = takePendingFirstInput()
    }
    if let firstInput {
      hub.submitHuman(firstInput)
    }
    if projectedStatus == nil {
      recomputeProjection(from: hub, preserveTimestampOnDoneToIdle: false)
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
  func requestFocusInquiry(preferredSessionId: String) {
    guard !isClosed, case .live(let hub) = binding, projectedStatus?.state == "waiting" else {
      return
    }
    let targetSessionId =
      hub.inquiries.contains { $0.sessionId == preferredSessionId }
      ? preferredSessionId
      : hub.currentInquiry?.sessionId
    guard let targetSessionId else { return }
    if let handler = onFocusInquiry {
      pendingFocusInquirySessionId = nil
      handler(targetSessionId)
    } else {
      pendingFocusInquirySessionId = targetSessionId
    }
  }

  @MainActor
  func consumePendingFocusInquirySessionId() -> String? {
    defer { pendingFocusInquirySessionId = nil }
    return pendingFocusInquirySessionId
  }

  @MainActor
  func syncConversationTitle(_ raw: String?) {
    let normalized = Self.normalizeTitle(raw)
    guard normalized != conversationTitle else { return }
    conversationTitle = normalized
    onTitleChange?()
  }

  /// 終了確定時・再接続前の再開接続キャンセル。`isClosed` は立てない。
  @MainActor
  func cancelResumeTask() {
    batchBodyChange {
      connectTaskToken &+= 1
      resumeTask?.cancel()
      resumeTask = nil
    }
  }

  @MainActor
  func detachForClose() {
    batchBodyChange {
      isClosed = true
      rebind = nil
      lastFatalSnapshot = nil
      cancelResumeTask()
      removeCurrentObserver()
      pendingFocusInquirySessionId = nil
      projectedStatus = nil
    }
    onChange = nil
    onFocusInquiry = nil
    hostView.streamModel?.cancelBackgroundWork()
    hostView.focusTarget = nil
    hostView.onHarnessKeyEquivalent = nil
    hostView.onHarnessKeyDown = nil
  }

  @MainActor
  private func handleHubEvent(_ event: HarnessHubEvent) {
    switch event {
    case .sessionsChanged, .inquiriesChanged, .unreadCompletionChanged:
      if case .live(let hub) = binding {
        recomputeProjection(from: hub, preserveTimestampOnDoneToIdle: isConsumingDone)
      }
      onChange?(.hubEvent(event))
    case .titleChanged(let next):
      syncConversationTitle(next)
      onChange?(.hubEvent(event))
    case .fatal(let reason):
      let snapshot = observedHub.map(Self.makeFatalSnapshot(from:))
      batchBodyChange {
        lastFatalSnapshot = snapshot
        removeCurrentObserver()
        binding = .failed(
          HarnessTextSanitizer.sanitizeErrorMessage(
            reason, fallback: "ACP プロセスが終了しました。"))
        clearProjection()
      }
    case .entriesAppended, .pendingChanged:
      onChange?(.hubEvent(event))
    }
  }

  private func batchBodyChange(_ work: () -> Void) {
    suppressBodyChangeCount += 1
    defer {
      suppressBodyChangeCount -= 1
      if suppressBodyChangeCount == 0, hasDeferredBodyChange {
        hasDeferredBodyChange = false
        onChange?(.bodyChanged)
      }
    }
    work()
  }

  private func markBodyChanged() {
    if suppressBodyChangeCount > 0 {
      hasDeferredBodyChange = true
    } else {
      onChange?(.bodyChanged)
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
  fileprivate func recomputeProjection(from hub: HarnessHub, preserveTimestampOnDoneToIdle: Bool) {
    if let pending = pendingFocusInquirySessionId,
      !hub.inquiries.contains(where: { $0.sessionId == pending })
    {
      pendingFocusInquirySessionId = nil
    }
    applyProjection(
      HarnessStatusProjection.derive(from: hub),
      preserveTimestampOnDoneToIdle: preserveTimestampOnDoneToIdle
    )
  }

  @MainActor
  fileprivate func clearProjection() {
    applyProjection(nil, preserveTimestampOnDoneToIdle: false)
  }

  @MainActor
  private func applyProjection(
    _ next: HarnessStatusProjection?,
    preserveTimestampOnDoneToIdle: Bool
  ) {
    let previous = projectedStatus
    let previousState = previous?.state
    guard let next else {
      guard previous != nil else { return }
      projectedStatus = nil
      pendingFocusInquirySessionId = nil
      onProjectionChange?(ProjectionChange(previousState: previousState, current: nil))
      return
    }
    let timestamp: Date
    if let previous, previous.state == next.state {
      timestamp = previous.stateChangedAt
    } else if let previous, preserveTimestampOnDoneToIdle,
      previous.state == "done", next.state == "idle"
    {
      timestamp = previous.stateChangedAt
    } else {
      timestamp = now()
    }
    let updated = TabAgentStatus(
      state: next.state,
      message: next.message.map(TabAgentStatus.Message.harness),
      stateChangedAt: timestamp,
      inquirySessionId: next.inquirySessionId,
      inquiryCount: next.inquiryCount
    )
    guard updated != previous else { return }
    projectedStatus = updated
    onProjectionChange?(ProjectionChange(previousState: previousState, current: updated))
  }

  @MainActor
  fileprivate static func makeFatalSnapshot(from hub: HarnessHub) -> HarnessConversationSnapshot {
    HarnessConversationSnapshot(
      cwd: hub.cwd,
      workspaceRootPath: hub.workspaceRootPath,
      title: hub.title,
      sessions: hub.sessionList.map { session in
        HarnessFrozenSession(
          id: session.id,
          seq: session.seq,
          kind: session.kind,
          parentId: session.parentId,
          role: session.role,
          roleSource: session.roleSource,
          model: session.currentModel,
          entries: session.transcript.committed
        )
      }
    )
  }
}
