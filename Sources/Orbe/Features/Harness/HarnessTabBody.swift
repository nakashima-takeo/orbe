import Foundation

enum HarnessTabUnavailableReason: Equatable {
  case databaseUnavailable(String)
  case corruptConversation
  case loadFailed(String)
}

enum HarnessConnectFailure: Equatable, Sendable {
  case adapterNotInstalled(HarnessAgentKind?)
  case other(String)

  var localizedMessage: String {
    switch self {
    case .adapterNotInstalled(let kind):
      if let kind {
        HarnessAdapterError.adapterNotInstalled(kind).localizedDescription
      } else {
        HarnessAdapterError.noAdapterInstalled.localizedDescription
      }
    case .other(let message):
      message
    }
  }

  static func from(_ error: Error) -> Self {
    if let adapterError = error as? HarnessAdapterError {
      switch adapterError {
      case .adapterNotInstalled(let kind):
        return .adapterNotInstalled(kind)
      case .noAdapterInstalled:
        return .adapterNotInstalled(nil)
      default:
        break
      }
    }
    let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    let capped = String(detail.unicodeScalars.prefix(HarnessTextSanitizer.maxToolTitleLimit * 16))
    let cleaned = HarnessTextSanitizer.sanitizeOutput(capped)
    let message =
      HarnessTextSanitizer.sanitizeOptionalTitle(
        cleaned, limit: HarnessTextSanitizer.maxToolTitleLimit)
      ?? "接続に失敗しました。"
    return .other(message)
  }
}

enum HarnessTabBinding {
  case dormant
  case saved(HarnessSavedConversation, failure: HarnessConnectFailure? = nil)
  case fresh(failure: HarnessConnectFailure? = nil)
  case live(HarnessHub)
  case failed(String)
  case unavailable(HarnessTabUnavailableReason)
}

/// ハーネスタブ固有の所有物（会話 ID・同期 cwd・ホストビュー・結合状態・ハブ購読・状態投影）。
final class HarnessTabBody {
  typealias Rebind = @MainActor (HarnessTabBody) -> Void

  struct ProjectionChange {
    let previousState: String?
    let current: TabAgentStatus?
  }

  let conversationId: UUID
  private(set) var cwd: String
  let hostView: HarnessTabHostView
  var binding: HarnessTabBinding
  private(set) var conversationTitle: String?
  private(set) var isClosed = false
  private(set) var pendingFirstInput: String?
  private(set) var projectedStatus: TabAgentStatus?
  private(set) var pendingFocusInquirySessionId: String?

  private var rebind: Rebind?
  private weak var observedHub: HarnessHub?
  private var observerId: UUID?
  private var connectTaskToken: UInt64 = 0
  private var isConsumingDone = false
  var resumeTask: Task<Void, Never>?
  var now: () -> Date = { Date() }

  var onTitleChange: (() -> Void)?
  var onCwdSync: (() -> Void)?
  var onProjectionChange: ((ProjectionChange) -> Void)?
  var onFocusInquiry: ((String) -> Void)?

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
    rebind = nil
    cancelResumeTask()
    connectTaskToken &+= 1
    let token = connectTaskToken
    resumeTask = make(token)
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
    rebind = nil
    binding = .saved(saved, failure: failure)
    syncConversationTitle(saved.title)
    if saved.cwd != cwd {
      cwd = saved.cwd
      onCwdSync?()
    }
  }

  @MainActor
  func attachHub(_ hub: HarnessHub) {
    guard !isClosed, hub.conversationId == conversationId.uuidString else { return }
    rebind = nil
    removeCurrentObserver()
    binding = .live(hub)
    syncConversationTitle(hub.title)
    observedHub = hub
    observerId = hub.addObserver { [weak self] event in
      MainActor.assumeIsolated {
        self?.handleHubEvent(event)
      }
    }
    if let input = takePendingFirstInput() {
      hub.submitHuman(input)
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
  func hasActiveInquiry(sessionId: String) -> Bool {
    guard !isClosed, case .live(let hub) = binding, projectedStatus?.state == "waiting" else {
      return false
    }
    return hub.inquiries.contains { $0.sessionId == sessionId }
  }

  @MainActor
  func requestFocusInquiry(sessionId: String) {
    guard hasActiveInquiry(sessionId: sessionId) else { return }
    if let handler = onFocusInquiry {
      pendingFocusInquirySessionId = nil
      handler(sessionId)
    } else {
      pendingFocusInquirySessionId = sessionId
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
    connectTaskToken &+= 1
    resumeTask?.cancel()
    resumeTask = nil
  }

  @MainActor
  func detachForClose() {
    isClosed = true
    rebind = nil
    cancelResumeTask()
    removeCurrentObserver()
    pendingFocusInquirySessionId = nil
    projectedStatus = nil
  }

  @MainActor
  private func handleHubEvent(_ event: HarnessHubEvent) {
    switch event {
    case .sessionsChanged, .inquiriesChanged, .unreadCompletionChanged:
      if case .live(let hub) = binding {
        recomputeProjection(from: hub, preserveTimestampOnDoneToIdle: isConsumingDone)
      }
    case .titleChanged(let next):
      syncConversationTitle(next)
    case .fatal(let reason):
      removeCurrentObserver()
      binding = .failed(reason)
      clearProjection()
    case .entriesAppended, .pendingChanged:
      break
    }
  }

  @MainActor
  private func recomputeProjection(from hub: HarnessHub, preserveTimestampOnDoneToIdle: Bool) {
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
  private func clearProjection() {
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
    if updated.state != "waiting" {
      pendingFocusInquirySessionId = nil
    }
    onProjectionChange?(ProjectionChange(previousState: previousState, current: updated))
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
