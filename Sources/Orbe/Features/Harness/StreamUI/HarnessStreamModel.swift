import AppKit
import SwiftUI

/// スクロール中の `@Observable` 再描画を避けるためのセッション別スクロール追跡器。
final class HarnessSessionScrollTracker {
  var visibleDisplayIndices: Set<Int> = []
  var lastJumpedTurnIndex: Int?
  var isPinnedToBottom = true

  var topVisibleDisplayIndex: Int? { visibleDisplayIndices.min() }
}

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
    var liveProgressBySession: [String: HarnessSessionLiveProgress] = [:]
  }

  let rootSessionId = "s1"
  let actions: HarnessStreamActions
  let localization: LocalizationStore
  let focusCoordinator = HarnessFocusCoordinator()
  let inquiryDock = HarnessInquiryDockModel()
  let composer = HarnessComposerModel()

  @ObservationIgnored private weak var body: HarnessTabBody?
  @ObservationIgnored var previewSource: PreviewSource?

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
  var displayedCommittedItems: [HarnessStreamItem] = []
  var displayedPendingItems: [HarnessStreamItem] = []
  var displayedTurnAnchorIDs: [String] = []
  var breadcrumbs: [HarnessBreadcrumbCrumb] = []
  var liveActivity: HarnessStreamLiveActivity = .hidden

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
  @ObservationIgnored var serialCounter: UInt64 = 0
  @ObservationIgnored var lastSyncedScreenMode: HarnessStreamScreenMode = .statePanel(.dormant)

  var activeDisplayedSessionId: String { inspectedSessionId ?? rootSessionId }

  /// 稼働中ハブへの直接参照（非ライブ・閉鎖済み時は `nil`）。
  var liveHub: HarnessHub? {
    guard let body, !body.isClosed, case .live(let hub) = body.binding else { return nil }
    return hub
  }

  var boundBody: HarnessTabBody? { body }

  init(
    body: HarnessTabBody,
    actions: HarnessStreamActions = .none,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    self.body = body
    self.actions = actions
    self.localization = localization
    inquiryDock.attach(stream: self)
    composer.attach(stream: self)
    bindFocusCoordinator()
    reloadAll()
    if let pendingSessionId = body.consumePendingFocusInquirySessionId() {
      handleFocusInquiry(sessionId: pendingSessionId)
    }
  }

  private init(
    preview: PreviewSource,
    actions: HarnessStreamActions,
    localization: LocalizationStore
  ) {
    self.body = nil
    self.previewSource = preview
    self.actions = actions
    self.localization = localization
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
      focusCoordinator.evacuateOtherInStream(in: boundBody?.hostView, isLive: isLive)
    }
    state.expandedOverrides[logId] = !current
    sessionStates[sid] = state
  }

  func toggleExpandAllLogs() {
    guard screenMode.isStream else { return }
    if expandAllLogs {
      focusCoordinator.evacuateOtherInStream(in: boundBody?.hostView, isLive: isLive)
    }
    expandAllLogs.toggle()
    for sid in sessionStates.keys {
      sessionStates[sid]?.expandedOverrides.removeAll()
    }
  }

  func jumpTurn(_ direction: HarnessTurnDirection) {
    guard case .stream = screenMode else { return }
    let sid = activeDisplayedSessionId
    let tracker = scrollTracker(for: sid)
    let topVisible: HarnessTurnNavigator.VisibleItem?
    if let idx = tracker.topVisibleDisplayIndex, displayedCommittedItems.indices.contains(idx) {
      let item = displayedCommittedItems[idx]
      topVisible = HarnessTurnNavigator.VisibleItem(
        turnIndex: item.turnIndex, isTurnAnchor: item.isTurnAnchor)
    } else {
      topVisible = nil
    }
    guard
      let target = HarnessTurnNavigator.nextTarget(
        direction: direction,
        turnAnchorIDs: displayedTurnAnchorIDs,
        topVisibleItem: topVisible,
        lastJumpedIndex: tracker.lastJumpedTurnIndex
      )
    else { return }

    tracker.lastJumpedTurnIndex = target.index
    tracker.isPinnedToBottom = false
    requestScroll(to: target.id, anchor: .top, animated: true, in: sid)
  }

  func handleKeyEquivalent(_ event: NSEvent) -> Bool {
    guard let action = HarnessStreamKeyAction.keyEquivalent(for: event) else { return false }
    performKeyAction(action)
    return true
  }

  func updateItemVisibility(displayIndex: Int, isVisible: Bool, in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    if isVisible {
      tracker.visibleDisplayIndices.insert(displayIndex)
    } else {
      tracker.visibleDisplayIndices.remove(displayIndex)
    }
  }

  func markUserScrollStarted(in sessionId: String) {
    scrollTracker(for: sessionId).lastJumpedTurnIndex = nil
    sessionStates[sessionId]?.scrollRequest = nil
  }

  func updateBottomPin(_ pinned: Bool, in sessionId: String) {
    scrollTracker(for: sessionId).isPinnedToBottom = pinned
  }

  func consumeScrollRequest(serial: UInt64, in sessionId: String) {
    if sessionStates[sessionId]?.scrollRequest?.serial == serial {
      sessionStates[sessionId]?.scrollRequest = nil
    }
  }

  func scrollTracker(for sessionId: String) -> HarnessSessionScrollTracker {
    if let existing = scrollTrackers[sessionId] { return existing }
    let created = HarnessSessionScrollTracker()
    scrollTrackers[sessionId] = created
    return created
  }

  func requestScroll(
    to targetId: String,
    anchor: UnitPoint,
    animated: Bool = false,
    in sessionId: String
  ) {
    serialCounter &+= 1
    var state = sessionStates[sessionId] ?? HarnessSessionViewState()
    state.scrollRequest = HarnessScrollRequest(
      targetId: targetId, anchor: anchor, animated: animated, serial: serialCounter)
    sessionStates[sessionId] = state
  }

  func makeSessionStreamData() -> HarnessSessionStreamData {
    let sid = activeDisplayedSessionId
    return HarnessSessionStreamData(
      sessionId: sid,
      meta: displayedSessionMeta,
      committedItems: displayedCommittedItems,
      pendingItems: displayedPendingItems,
      scrollRequest: sessionStates[sid]?.scrollRequest,
      isLogExpanded: { [weak self] logId in self?.isLogExpanded(logId, in: sid) ?? false },
      onToggleLog: { [weak self] logId in self?.toggleLogExpanded(logId, in: sid) },
      onOpenSession: { [weak self] targetId in self?.inspectSession(targetId) },
      onItemVisibilityChange: { [weak self] idx, visible in
        self?.updateItemVisibility(displayIndex: idx, isVisible: visible, in: sid)
      },
      onUserScrollStart: { [weak self] in self?.markUserScrollStarted(in: sid) },
      onBottomPinChange: { [weak self] pinned in self?.updateBottomPin(pinned, in: sid) },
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
    focusCoordinator.evacuateOtherInStream(in: boundBody?.hostView, isLive: isLive)
    let previousId = activeDisplayedSessionId
    sessionStates[previousId]?.scrollRequest = nil
    inspectedSessionId = normalized
    let nextId = activeDisplayedSessionId
    sessionStates[nextId]?.scrollRequest = nil
    pendingMarkdownSlot = nil
    clearCurrentSessionReuseTables()
    scrollTracker(for: nextId).lastJumpedTurnIndex = nil
  }

  func clearCurrentSessionReuseTables() {
    currentSessionMarkdownReuse.removeAll()
    currentSessionDiffReuse.removeAll()
  }
}

extension HarnessStreamModel {
  static func preview(
    screenMode: HarnessStreamScreenMode,
    cwd: String = "/Users/demo/orbe",
    sessions: [HarnessStreamSessionSummary] = [],
    entriesBySession: [String: [HarnessEntry]] = [:],
    pendingBySession: [String: [HarnessPendingEntry]] = [:],
    activeGroupsByParent: [String: [HarnessGroupTracker.GroupSnapshot]] = [:],
    inquiries: [HarnessInquiry] = [],
    waitsBySession: [String: [HarnessWait]] = [:],
    liveProgressBySession: [String: HarnessSessionLiveProgress] = [:],
    inspectedSessionId: String? = nil,
    expandAllLogs: Bool = false,
    approvalPolicy: HarnessApprovalPolicy = .auto,
    isApprovalPolicySwitching: Bool = false,
    hasUnappliedStrictApprovalDowngrade: Bool = false,
    actions: HarnessStreamActions = .none,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) -> HarnessStreamModel {
    let source = PreviewSource(
      screenMode: screenMode,
      cwd: cwd,
      sessions: sessions,
      entriesBySession: entriesBySession,
      pendingBySession: pendingBySession,
      activeGroupsByParent: activeGroupsByParent,
      inquiries: inquiries,
      waitsBySession: waitsBySession,
      approvalPolicy: approvalPolicy,
      isApprovalPolicySwitching: isApprovalPolicySwitching,
      hasUnappliedStrictApprovalDowngrade: hasUnappliedStrictApprovalDowngrade,
      liveProgressBySession: liveProgressBySession
    )
    let model = HarnessStreamModel(
      preview: source, actions: actions, localization: localization)
    if let inspectedSessionId {
      model.inspectSession(inspectedSessionId)
    }
    if expandAllLogs {
      model.toggleExpandAllLogs()
    }
    return model
  }
}
