import Foundation

/// ハーネスタブ固有の所有物（会話 ID・同期 cwd・ホストビュー・結合状態・ハブ購読・状態投影）。
final class HarnessTabBody {
  typealias Rebind = @MainActor (HarnessTabBody) -> Void

  /// 実行中の接続タスクと、その世代・開始時刻（寿命を一体で扱う）。世代が一致する実行中タスクだけが
  /// 接続の確立・失敗・後片付けを確定できる。
  private struct ActiveConnectTask {
    let token: UInt64
    let startedAt: Date
    let connectingTarget: HarnessConnectTarget?
    let task: Task<Void, Never>
  }

  let conversationId: UUID
  private(set) var cwd: String {
    didSet { if cwd != oldValue { markBodyChanged() } }
  }
  let hostView: HarnessTabHostView
  let stash = HarnessStash()
  var binding: HarnessTabBinding {
    didSet { markBodyChanged() }
  }
  private(set) var conversationTitle: String?
  private(set) var isClosed = false
  /// 初回接続中に預かる入力。Stash 由来の項目は、エンジンへ渡すまで `stash` にも残る。
  private(set) var pendingFirstInput: HarnessHumanInput? {
    didSet { if pendingFirstInput != oldValue { markBodyChanged() } }
  }
  var projectedStatus: TabAgentStatus?
  var pendingFocusInquirySessionId: String?

  private var rebind: Rebind?
  private weak var observedHub: HarnessHub?
  private var observerId: UUID?
  /// 接続タスクの世代の採番元（取消でも進め、取り消した世代を再利用しない）。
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

  var onTitleChange: (() -> Void)?
  var onCwdSync: (() -> Void)?
  var onProjectionChange: ((ProjectionChange) -> Void)?
  var onFocusInquiry: ((String) -> Void)?
  var onChange: ((Change) -> Void)?
  /// 会話を、終わっていないジョブの実行が使っているか。
  var isUsedByJobRun: () -> Bool = { false }

  var isDormant: Bool {
    if case .dormant = binding { return true }
    return false
  }

  var isConnecting: Bool { activeConnectTask != nil }
  var connectingStartedAt: Date? { activeConnectTask?.startedAt }
  /// 初回接続中に実際に起動している CLI とモデル（再開接続・未接続では `nil`）。
  var connectingTarget: HarnessConnectTarget? { activeConnectTask?.connectingTarget }
  var resumeTask: Task<Void, Never>? { activeConnectTask?.task }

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

  func setPendingFirstInput(_ input: HarnessHumanInput) {
    let isBlank = input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    pendingFirstInput = isBlank ? nil : input
  }

  func takePendingFirstInput() -> HarnessHumanInput? {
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
          onCwdSync?()
        }
      }
      recomputeProjection()
    }
  }

  /// 接続タスクを経ないライブ結合。実行中の接続タスクは取り消し、ライブと接続中を排他に保つ。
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

  /// ライブ結合の本体（バッチ内専用）。初回入力は購読登録より前に同期投入し、通知が出る時点で
  /// ライブ化・初回入力消費・ターン開始がそろうようにする。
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
    onTitleChange?()
  }

  @MainActor
  func detachForClose() {
    onChange = nil
    onFocusInquiry = nil
    onProjectionChange = nil
    stash.onChange = nil
    isClosed = true
    rebind = nil
    if case .failed(let reason, let snapshot) = binding, snapshot != nil {
      binding = .failed(reason, snapshot: nil)
    }
    cancelResumeTask()
    removeCurrentObserver()
    pendingFocusInquirySessionId = nil
    projectedStatus = nil
    hostView.streamModel?.cancelBackgroundWork()
    hostView.focusTarget = nil
    hostView.onHarnessKeyEquivalent = nil
    hostView.onHarnessFaceAction = nil
    hostView.onHarnessKeyDown = nil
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
    case .entriesAppended, .pendingChanged, .liveProgressChanged, .contextUsageChanged,
      .recoveredInput:
      onChange?(.hubEvent(event))
    }
  }

  /// 複合変更を 1 回の `.bodyChanged` へ畳む。バッチ内で取り出した未送信の初回入力も同じ通知で運ぶ。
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

/// 接続タスクの原子操作（世代トークン・接続中状態・初回入力・結合状態を 1 バッチで確定する）。
extension HarnessTabBody {
  @MainActor
  func isCurrentConnectTask(token: UInt64) -> Bool {
    activeConnectTask?.token == token
  }

  /// 接続タスクを開始する。初回入力と開始時の結合状態を同じバッチで確定し、`.bodyChanged` を 1 回だけ出す。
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

  /// 接続確立。接続中の解除とライブ結合を 1 バッチで確定する（世代交代・閉鎖済み・別会話なら `false`）。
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

  /// 接続失敗。接続中の解除と失敗状態を 1 バッチで確定し、必要なら未送信の初回入力を出どころへ戻す。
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

  /// 接続タスク終了時の後片付け（キャンセル・早期脱出）。未送信の `.fresh` 初回入力は出どころへ戻す。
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

  /// 終了確定時・閉鎖時の接続キャンセル（`isClosed` は立てない）。未送信の初回入力は出どころへ戻さず破棄する。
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

  /// 結合を確定し直す操作の共通前処理（バッチ内専用）。未消費の休眠再結合を捨て、実行中の接続を取り消す。
  func resetConnectionLocked() {
    rebind = nil
    cancelActiveConnectTaskLocked()
  }

  /// 実行中の接続タスクを取り消して世代を進める（バッチ内専用）。
  func cancelActiveConnectTaskLocked() {
    connectTaskToken &+= 1
    activeConnectTask?.task.cancel()
    activeConnectTask = nil
  }

  /// 未送信の初回入力を取り出し、バッチ終了の `.bodyChanged` で出どころへ戻す（バッチ内専用）。
  func recoverPendingFirstInputLocked() {
    if let unsent = takePendingFirstInput() {
      deferredRecoveredUnsentFirstInput = unsent
    }
  }

  /// 接続失敗の結合状態を確定する（バッチ内専用）。
  func applyConnectFailureLocked(
    binding failureBinding: HarnessTabBinding,
    recoverUnsentFirstInput: Bool
  ) {
    if recoverUnsentFirstInput {
      recoverPendingFirstInputLocked()
    }
    binding = failureBinding
  }
}
