import AppKit
import SwiftUI

/// 上限付き挿入順キャッシュ（確定 Markdown・確定 diff 専用）。
struct HarnessBoundedCache<Key: Hashable, Value> {
  private let limit: Int
  private var storage: [Key: Value] = [:]
  private var order: [Key] = []

  init(limit: Int) {
    self.limit = max(1, limit)
  }

  mutating func value(for key: Key, make: () -> Value) -> Value {
    if let cached = storage[key] { return cached }
    let created = make()
    if storage.count >= limit, !order.isEmpty {
      let oldest = order.removeFirst()
      storage.removeValue(forKey: oldest)
    }
    storage[key] = created
    order.append(key)
    return created
  }
}

/// ハーネスタブの単一ストリーム画面状態・セッション別展開状態・ターンジャンプ・キャッシュを統括する。
/// 所有方向を一方向に固定するため `HarnessTabBody` への参照は `weak` とする。
@MainActor
@Observable
final class HarnessStreamModel {
  struct PreviewSource {
    let screenMode: HarnessStreamScreenMode
    let cwd: String
    let sessions: [HarnessStreamSessionSummary]
    let entriesBySession: [String: [HarnessEntry]]
    let pendingBySession: [String: [HarnessPendingEntry]]
    let activeGroupsByParent: [String: [HarnessGroupTracker.GroupSnapshot]]
    let inquiries: [HarnessInquiry]
    let waitsBySession: [String: [HarnessWait]]
    var isLiveOverride: Bool?
    var hasRunningTurn = false
    var isModelSwitching = false
    var approvalPolicy: HarnessApprovalPolicy = .auto
    var isApprovalPolicySwitching = false
    var hasUnappliedStrictApprovalDowngrade = false
    var queuedHumanInputs: [String] = []
    /// 固定時刻。非 `nil` のとき経過秒・光流・生成中キャレットを時間変化させず静止描画する。
    var previewNow: Date?
    /// プレビューセッションのターン開始時刻（経過秒の決定論的描画用）。
    var previewTurnStartedAt: Date?
    var contextUsageBySession: [String: HarnessContextUsage] = [:]
    var workingLocation: HarnessWorkingLocation?
  }

  let rootSessionId = "s1"
  let actions: HarnessStreamActions
  let localization: LocalizationStore
  let focusCoordinator = HarnessFocusCoordinator()
  let inquiryDock = HarnessInquiryDockModel()
  let composer = HarnessComposerModel()
  /// 3 CLI のプラン使用量（アプリ全体で共有。プレビューでは `nil`）。
  let usageStore: HarnessUsageStore?
  let turnSpine = HarnessTurnSpineModel()

  @ObservationIgnored private weak var body: HarnessTabBody?
  @ObservationIgnored var previewSource: PreviewSource?
  /// カード直結ポップオーバーのアンカー記録（観測対象外）。
  @ObservationIgnored let popoverAnchorHost = HarnessPopoverAnchorHost()
  /// 意図的な中断の世代。閉じたあとに完了した親 CLI 切替の失敗が中断由来なら出さないための比較に使う。
  @ObservationIgnored var interruptGeneration: UInt64 = 0
  /// このタブに開いているカード直結ポップオーバーの種別（トリガーとフッター帯の開状態の描画用）。
  var activePopoverKind: HarnessPopoverAnchorKind?
  /// 閉じたあとに失敗した親 CLI 切替の一時エラー（接続状態のバナーとは独立）。
  var transientHandoffError: String?

  var screenMode: HarnessStreamScreenMode = .statePanel(.dormant)
  var sessions: [HarnessStreamSessionSummary] = []
  var inquiries: [HarnessInquiry] = []
  var isLive = false
  var hasRunningTurn = false
  var isModelSwitching = false
  var approvalPolicy: HarnessApprovalPolicy = .auto
  var isApprovalPolicySwitching = false
  var hasUnappliedStrictApprovalDowngrade = false
  var queuedHumanInputs: [String] = []
  private(set) var inspectedSessionId: String?
  private(set) var expandAllLogs = false
  private(set) var inquiryFocusRequest: HarnessInquiryFocusRequest?
  var sessionStates: [String: HarnessSessionViewState] = [:]

  var displayedSessionMeta: HarnessSessionMeta?
  /// 表示中セッションの単一表示列（確定末尾と進行中先頭を継ぎ合わせた唯一の表示状態）。
  var displayedItems: [HarnessStreamItem] = []
  var displayedTurnAnchorIDs: [String] = []
  var breadcrumbs: [HarnessBreadcrumbCrumb] = []
  /// ライブ進捗の詳細。高頻度に変わるため、ライブキャップと確認カードの裏稼働リンクの末端だけが読む。
  private(set) var liveActivity: HarnessStreamLiveActivity = .hidden
  /// ライブキャップと稼働中カード外枠を出すか（`liveActivity` から導く粗い真偽）。
  private(set) var showsLiveStrip = false
  /// 表示中セッションが回答を生成中か（`liveActivity` から導く粗い真偽）。
  private(set) var isDisplayedStreaming = false
  /// 確認待ちの間に予約入力欄を展開しているか。問い合わせが無いときは常に `false`。
  private(set) var isComposerExpandedDuringInquiry = false
  /// 表示中セッションのコンテキスト使用量。高頻度に変わるため確定履歴・進行中表示とは独立に更新する（非ライブ時は `nil`）。
  private(set) var displayedContextUsage: HarnessContextUsage?
  /// 作業場所（フォルダ・ブランチ）。`refreshWorkingLocation()` の契機でだけ読み直す。
  private(set) var workingLocation: HarnessWorkingLocation?

  @ObservationIgnored var liveProgressById: [String: HarnessSessionLiveProgress] = [:]
  @ObservationIgnored var scrollTrackers: [String: HarnessSessionScrollTracker] = [:]
  @ObservationIgnored var committedMarkdownCache = HarnessBoundedCache<String, [PrCommentBlock]>(
    limit: 256)
  @ObservationIgnored var committedDiffCache = HarnessBoundedCache<
    HarnessDiffCacheKey, HarnessDiffResult
  >(limit: 128)
  @ObservationIgnored var currentSessionMarkdownReuse: [String: [PrCommentBlock]] = [:]
  @ObservationIgnored var currentSessionDiffReuse: [HarnessDiffCacheKey: HarnessDiffResult] = [:]
  @ObservationIgnored var pendingMarkdownSlot: (text: String, blocks: [PrCommentBlock])?
  /// 確定履歴の投影（確定キャッシュ専用）・進行中出力の投影（非キャッシュ）・直近に投影した生の進行中配列。
  @ObservationIgnored var committedProjection = HarnessStreamEntryMapper.CommittedProjection.empty
  @ObservationIgnored var pendingProjection = HarnessStreamEntryMapper.PendingProjection.empty
  @ObservationIgnored var lastProjectedPendingEntries: [HarnessPendingEntry]?
  /// 進行中末尾の回答 ID（生成中キャレットの付与先）。
  @ObservationIgnored var streamingMessageItemId: String?
  @ObservationIgnored var serialCounter: UInt64 = 0
  @ObservationIgnored var lastSyncedScreenMode: HarnessStreamScreenMode = .statePanel(.dormant)

  var activeDisplayedSessionId: String { inspectedSessionId ?? rootSessionId }

  /// 確認カードを表示中か（ライブかつ問い合わせあり）。
  var hasActiveInquiry: Bool { isLive && !inquiries.isEmpty }

  /// 入力欄をマウントするか。確認待ちの間は予約入力を展開したときだけマウントする。
  var showsComposerInput: Bool { !hasActiveInquiry || isComposerExpandedDuringInquiry }

  /// プレビューの固定時刻（本番では常に `nil`）。
  var previewNow: Date? { previewSource?.previewNow }

  /// 稼働中ハブへの直接参照（非ライブ・閉鎖済み時は `nil`）。
  var liveHub: HarnessHub? {
    guard let body, !body.isClosed, case .live(let hub) = body.binding else { return nil }
    return hub
  }

  var boundBody: HarnessTabBody? { body }

  init(
    body: HarnessTabBody,
    actions: HarnessStreamActions = .none,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault),
    usageStore: HarnessUsageStore? = nil
  ) {
    self.body = body
    self.actions = actions
    self.localization = localization
    self.usageStore = usageStore
    inquiryDock.attach(stream: self)
    composer.attach(stream: self)
    bindFocusCoordinator()
    reloadAll()
    if let pendingSessionId = body.consumePendingFocusInquirySessionId() {
      handleFocusInquiry(sessionId: pendingSessionId)
    }
  }

  init(
    preview: PreviewSource,
    actions: HarnessStreamActions,
    localization: LocalizationStore,
    usageStore: HarnessUsageStore?
  ) {
    self.body = nil
    self.previewSource = preview
    self.actions = actions
    self.localization = localization
    self.usageStore = usageStore
    inquiryDock.attach(stream: self)
    composer.attach(stream: self)
    bindFocusCoordinator()
    reloadAll()
  }

  private func bindFocusCoordinator() {
    focusCoordinator.onActiveFocusChange = { [weak self] focus in
      self?.composer.setComposerFocused(focus == .composer)
    }
  }

  func handleBodyChange(_ change: HarnessTabBody.Change) {
    switch change {
    case .bodyChanged:
      reloadAll()
    case .hubEvent(let event):
      handleHubEvent(event)
    }
  }

  /// `⌘⌘` Attention ジャンプ受信。対象セッションへ切替し、確認ドックの選択・優先焦点・トークンを同期更新する。
  func handleFocusInquiry(sessionId: String) {
    if sessionId == rootSessionId {
      inspectSession(nil)
    } else if sessions.contains(where: { $0.id == sessionId }) {
      inspectSession(sessionId)
    }
    inquiryDock.selectInquiry(forSession: sessionId)
    focusCoordinator.preferInquiryDock()
    serialCounter &+= 1
    inquiryFocusRequest = HarnessInquiryFocusRequest(sessionId: sessionId, serial: serialCounter)
    handleDockFocusViewAttached()
  }

  /// 作業場所を読み直し、値が変わったときだけ更新する。初期表示・会話の差し替え・ターン完了・タブ選択・前面復帰で呼び、
  /// 高頻度の使用量通知やストリーミングでは呼ばない（`git checkout` への追従はこの契機の粒度で足りる）。
  func refreshWorkingLocation() {
    let next =
      if let preview = previewSource {
        preview.workingLocation
      } else {
        HarnessWorkingLocation.resolve(cwd: resolvedCwdPath())
      }
    guard next != workingLocation else { return }
    workingLocation = next
  }

  func inspectSession(_ sessionId: String?) {
    let normalized = sessionId == rootSessionId ? nil : sessionId
    if let normalized, !sessions.contains(where: { $0.id == normalized }) { return }
    guard inspectedSessionId != normalized else { return }
    applyDisplayedSessionSwitch(to: normalized)
    rebuildDisplayedSession()
    actions.onStreamStateChanged()
  }

  func cycleSession(_ direction: HarnessTurnDirection) {
    guard sessions.count > 1 else { return }
    let currentIndex = sessions.firstIndex { $0.id == activeDisplayedSessionId } ?? 0
    let count = sessions.count
    let nextIndex =
      direction == .next ? (currentIndex + 1) % count : (currentIndex - 1 + count) % count
    let nextId = sessions[nextIndex].id
    inspectSession(nextId == rootSessionId ? nil : nextId)
  }

  func isLogExpanded(_ logId: String, in sessionId: String? = nil) -> Bool {
    let sid = sessionId ?? activeDisplayedSessionId
    return sessionStates[sid]?.expandedOverrides[logId] ?? expandAllLogs
  }

  func toggleLogExpanded(_ logId: String, in sessionId: String? = nil) {
    let sid = sessionId ?? activeDisplayedSessionId
    var state = sessionStates[sid] ?? HarnessSessionViewState()
    let current = state.expandedOverrides[logId] ?? expandAllLogs
    if current, sid == activeDisplayedSessionId {
      evacuateOtherInStream()
    }
    state.expandedOverrides[logId] = !current
    sessionStates[sid] = state
  }

  func toggleExpandAllLogs() {
    guard screenMode.isStream else { return }
    if expandAllLogs {
      evacuateOtherInStream()
    }
    expandAllLogs.toggle()
    for sid in sessionStates.keys {
      sessionStates[sid]?.expandedOverrides.removeAll()
    }
  }

  func handleKeyEquivalent(_ event: NSEvent) -> Bool {
    guard let action = HarnessStreamKeyAction.keyEquivalent(for: event) else { return false }
    if action == .toggleModelPalette, event.isARepeat { return true }
    performKeyAction(action)
    return true
  }

  func makeSessionStreamData() -> HarnessSessionStreamData {
    let sid = activeDisplayedSessionId
    return HarnessSessionStreamData(
      sessionId: sid,
      meta: displayedSessionMeta,
      items: displayedItems,
      streamingCaretItemId: isDisplayedStreaming ? streamingMessageItemId : nil,
      isStaticPreview: previewNow != nil,
      turnSpine: turnSpine,
      scrollRequest: sessionStates[sid]?.scrollRequest,
      isLogExpanded: { [weak self] logId in self?.isLogExpanded(logId, in: sid) ?? false },
      onToggleLog: { [weak self] logId in self?.toggleLogExpanded(logId, in: sid) },
      onOpenSession: { [weak self] targetId in self?.inspectSession(targetId) },
      onItemVisibilityChange: { [weak self] itemId, visible in
        self?.updateItemVisibility(itemId: itemId, isVisible: visible, in: sid)
      },
      onUserScrollStart: { [weak self] in self?.markUserScrollStarted(in: sid) },
      onBottomPinChange: { [weak self] pinned in self?.updateBottomPin(pinned, in: sid) },
      onNearBottomChange: { [weak self] atBottom in self?.updateNearBottom(atBottom, in: sid) },
      onConsumeScrollRequest: { [weak self] serial in
        self?.consumeScrollRequest(serial: serial, in: sid)
      }
    )
  }

  func performKeyAction(_ action: HarnessStreamKeyAction) {
    switch action {
    case .jumpPreviousTurn: jumpTurn(.previous)
    case .jumpNextTurn: jumpTurn(.next)
    case .toggleExpandAllLogs: toggleExpandAllLogs()
    case .cyclePreviousSession: cycleSession(.previous)
    case .cycleNextSession: cycleSession(.next)
    case .toggleModelPalette:
      guard isLive else { return }
      composer.disarmInterrupt()
      openModelPalette()
    }
  }

  @discardableResult
  func resetInspectedSessionIfMissing() -> Bool {
    if let sid = inspectedSessionId, !sessions.contains(where: { $0.id == sid }) {
      applyDisplayedSessionSwitch(to: nil)
      return true
    }
    return false
  }

  private func applyDisplayedSessionSwitch(to normalized: String?) {
    evacuateOtherInStream()
    let previousId = activeDisplayedSessionId
    sessionStates[previousId]?.scrollRequest = nil
    inspectedSessionId = normalized
    let nextId = activeDisplayedSessionId
    sessionStates[nextId]?.scrollRequest = nil
    pendingMarkdownSlot = nil
    lastProjectedPendingEntries = nil
    clearCurrentSessionReuseTables()
    let nextTracker = scrollTracker(for: nextId)
    nextTracker.lastJumpedTurnIndex = nil
    nextTracker.isNearBottom = nil
    turnSpine.clearHighlight()
  }

  /// ストリーム領域の `.other` 選択を、入力欄・確認カード・ホストの順で今見えている着地先へ同期退避する。
  func evacuateOtherInStream() {
    focusCoordinator.evacuateOtherInStream(
      in: boundBody?.hostView,
      isLive: isLive,
      hasActiveInquiry: hasActiveInquiry,
      showsComposerInput: showsComposerInput
    )
  }

  /// ライブ進捗の単一更新口。詳細（`liveActivity`）と、外枠・キャップ有無の粗い真偽（`showsLiveStrip`）、
  /// 生成中キャレット有無の粗い真偽（`isDisplayedStreaming`）を差分同期し、詳細だけが変わる更新で
  /// 粗い真偽の購読者（カード外枠・ストリーム）を再評価させない。
  func applyLiveActivity(_ next: HarnessStreamLiveActivity) {
    if liveActivity != next {
      liveActivity = next
    }
    if showsLiveStrip != next.showsStrip {
      showsLiveStrip = next.showsStrip
    }
    if isDisplayedStreaming != next.isDisplayedStreaming {
      isDisplayedStreaming = next.isDisplayedStreaming
    }
  }

  func updateComposerExpandedDuringInquiry(_ expanded: Bool) {
    if isComposerExpandedDuringInquiry != expanded {
      isComposerExpandedDuringInquiry = expanded
    }
  }

  func clearCurrentSessionReuseTables() {
    currentSessionMarkdownReuse.removeAll()
    currentSessionDiffReuse.removeAll()
  }

  /// 表示中セッションのコンテキスト使用量の単一更新口（差分があるときだけ購読者へ通知する）。
  func setDisplayedContextUsage(_ usage: HarnessContextUsage?) {
    if displayedContextUsage != usage {
      displayedContextUsage = usage
    }
  }
}
