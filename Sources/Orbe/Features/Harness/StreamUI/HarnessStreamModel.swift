import AppKit
import SwiftUI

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
    var draftPresentation: HarnessDraftPresentation?
    var isFreshConnecting = false
    var isFreshFailure = false
    var pendingFirstInput: String?
    var connectingStartedAt: Date?
    var rootExhaustedStop: HarnessFallbackExhaustedDetail?
  }

  let rootSessionId = "s1"
  let actions: HarnessStreamActions
  let localization: LocalizationStore
  let focusCoordinator = HarnessFocusCoordinator()
  let inquiryDock = HarnessInquiryDockModel()
  let composer = HarnessComposerModel()
  /// 3 CLI のプラン使用量（アプリ全体で共有。プレビューでは `nil`）。
  let usageStore: HarnessUsageStore?
  /// フッター帯・Usage・`⌘M` が読むフォールバックの判定材料（タブ所属 workspace の実効設定と温存）。
  @ObservationIgnored var fallbackPolicy = HarnessFallbackPolicyReader()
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
  /// 親の全候補枯渇の停止（閉じるまで上端バナーに示す）。
  var rootExhaustedStop: HarnessFallbackExhaustedDetail?

  var screenMode: HarnessStreamScreenMode = .statePanel(.dormant)
  /// 0 ターン目（ドラフト・初回接続中・初回失敗）の構成表示。それ以外は `nil`。
  var draftPresentation: HarnessDraftPresentation?
  /// 初回入力の接続中か。
  var isFreshConnecting = false
  /// 初回接続に失敗して入力待ちか。
  var isFreshFailure = false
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

  /// 表示中セッションの単一表示列（確定履歴と進行中回答を合成した唯一の表示状態）。
  var displayedItems: [HarnessStreamItem] = []
  var displayedTurnAnchorIDs: [String] = []
  var breadcrumbs: [HarnessBreadcrumbCrumb] = []
  /// 進行中状態の詳細。高頻度に変わるためストリーム末尾行とコンポーザー上段行の末端だけが読む。
  private(set) var liveActivity: HarnessStreamLiveActivity = .hidden
  /// コンポーザー上段へ静かな進行中 1 行（スクロール離脱時・裏稼働時）を出すか（粗い真偽）。
  private(set) var showsComposerLiveStatus = false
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
  /// 同一セッション内でストリーム末尾進行中行が非表示→表示へ転じた瞬間を検知するための直前値。
  @ObservationIgnored var lastLiveActivityShowsInline = false
  @ObservationIgnored var lastSyncedScreenMode: HarnessStreamScreenMode = .statePanel(.dormant)
  /// 直近の投影の終わりに上端バナーを出していたか（消える遷移で焦点を退避する判定に使う）。
  @ObservationIgnored var lastSyncedHadBanner = false
  /// 初回接続中に送った入力（本物の発話が届くまで仮の発話カードとして表示する）。
  @ObservationIgnored var inFlightFreshFirstInput: String?
  /// 初回接続の失敗で入力欄へ戻した原文（自動再接続で送り直してよいかの照合に使う）。
  @ObservationIgnored var recoveredFreshFailureInput: String?

  var activeDisplayedSessionId: String { inspectedSessionId ?? rootSessionId }

  /// 確認カードを表示中か（ライブかつ問い合わせあり）。
  var hasActiveInquiry: Bool { isLive && !inquiries.isEmpty }

  var isDraft: Bool { screenMode.isDraft }

  /// カード直結ポップオーバーの配置（0 ターン目の中央カードは下、ストリームは上）。
  var popoverPlacement: HarnessPopoverPlacement { isDraft ? .below : .above }

  /// 入力の編集・送信と、入力に付随する操作（モデル・承認ポリシー・`/` 補完・入力履歴・外部挿入）ができるか。
  var canCompose: Bool { isLive || isDraft || isFreshFailure }

  /// `Esc` 2 回連打で中断できるか（稼働中ターンまたは初回接続中）。
  var canInterrupt: Bool { (isLive && hasRunningTurn) || isFreshConnecting }

  /// 会話を一括中断できるか（`⌃C`・通常ツールバーの停止ボタン・プレビュー中断。確認待ちを含む）。
  var canStop: Bool { canInterrupt || hasActiveInquiry }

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

  func handleBodyChange(_ change: HarnessTabBody.Change) {
    switch change {
    case .bodyChanged(let recoveredUnsentFirstInput):
      reloadAll(recoveredUnsentFirstInput: recoveredUnsentFirstInput)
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
    collapseEmptyComposerIfNeeded(movingToOther: false)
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

  func makeSessionStreamData() -> HarnessSessionStreamData {
    let sid = activeDisplayedSessionId
    return HarnessSessionStreamData(
      sessionId: sid,
      items: displayedItems,
      showsEmptyPlaceholder: !isFreshConnecting && !isFreshFailure && !hasRunningTurn,
      streamingCaretItemId: isDisplayedStreaming ? streamingMessageItemId : nil,
      isStaticPreview: previewNow != nil,
      turnSpine: turnSpine,
      scrollRequest: sessionStates[sid]?.scrollRequest,
      isPinnedToBottom: { [weak self] in self?.scrollTracker(for: sid).isPinnedToBottom ?? false },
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
      canCompose: canCompose,
      hasActiveInquiry: hasActiveInquiry,
      showsComposerInput: showsComposerInput
    )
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

extension HarnessStreamModel {
  /// 進行中状態の単一更新口。詳細（`liveActivity`）と粗い真偽（`showsComposerLiveStatus`・`isDisplayedStreaming`）を
  /// 差分同期し、同一セッション内で末尾進行中行が非表示→表示へ転じたときだけ下端ピン追従を発行する。
  func applyLiveActivity(
    _ next: HarnessStreamLiveActivity,
    allowsAutoScrollOnAppear: Bool = true
  ) {
    let wasShowingInline = lastLiveActivityShowsInline
    lastLiveActivityShowsInline = next.showsInline
    if liveActivity != next { liveActivity = next }
    if isDisplayedStreaming != next.isDisplayedStreaming {
      isDisplayedStreaming = next.isDisplayedStreaming
    }
    syncComposerLiveStatus()
    if allowsAutoScrollOnAppear, !wasShowingInline, next.showsInline {
      autoScrollToBottomIfPinned(in: activeDisplayedSessionId)
    }
  }

  /// コンポーザー上段の静かな進行中 1 行の表示可否を単一経路で差分同期する。
  func syncComposerLiveStatus() {
    let next: Bool
    if hasActiveInquiry {
      next = false
    } else if liveActivity.showsInline {
      next = scrollTracker(for: activeDisplayedSessionId).isNearBottom == false
    } else if liveActivity.isBackgroundWorking {
      next = true
    } else {
      next = false
    }
    if showsComposerLiveStatus != next { showsComposerLiveStatus = next }
  }
}
