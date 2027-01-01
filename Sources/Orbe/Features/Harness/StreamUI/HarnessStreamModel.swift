import AppKit
import SwiftUI

@MainActor
@Observable
final class HarnessStreamModel {
  let rootSessionId = HarnessStreamSessionSummary.rootSessionId
  let actions: HarnessStreamActions
  let localization: LocalizationStore
  let focusCoordinator = HarnessFocusCoordinator()
  let inquiryDock = HarnessInquiryDockModel()
  let trustPrompt = HarnessTrustPromptModel()
  let composer = HarnessComposerModel()
  let stash: HarnessStash
  let usageStore: HarnessUsageStore?
  @ObservationIgnored var fallbackPolicy = HarnessFallbackPolicyReader()
  @ObservationIgnored var efforts: HarnessDefaultEffortSource?
  let turnSpine = HarnessTurnSpineModel()
  let search = HarnessStreamSearchModel()

  var home: HomeScreenModel?

  @ObservationIgnored private weak var body: HarnessTabBody?
  @ObservationIgnored private(set) weak var hostView: HarnessTabHostView?
  @ObservationIgnored var previewSource: PreviewSource?
  @ObservationIgnored let popoverAnchorHost = HarnessPopoverAnchorHost()
  @ObservationIgnored var interruptGeneration: UInt64 = 0
  var activePopoverKind: HarnessPopoverAnchorKind?
  var transientHandoffError: String?
  var rootExhaustedStop: HarnessFallbackExhaustedDetail?

  var screenMode: HarnessStreamScreenMode = .statePanel(.dormant)
  var draftPresentation: HarnessDraftPresentation?
  var isFreshConnecting = false
  var isFreshFailure = false
  var connectingStashSeq: Int?
  var failedFreshInput: HarnessHumanInput?
  var sessions: [HarnessStreamSessionSummary] = []
  var inquiries: [HarnessInquiry] = []
  var isLive = false
  var hasRunningTurn = false
  var queuesHumanInput = false
  var isModelSwitching = false
  var nextTurnModel: HarnessNextTurnModel?
  var conversationEffort: HarnessEffortDisplay?
  var approvalPolicy: HarnessApprovalPolicy = .auto
  var isApprovalPolicySwitching = false
  var hasUnappliedStrictApprovalDowngrade = false
  var queuedHumanInputs: [HarnessQueuedInput] = []
  var acceptsSteering = false
  private(set) var inspectedSessionId: String?
  private(set) var expandAllLogs = false
  private(set) var inquiryFocusRequest: HarnessInquiryFocusRequest?
  var sessionStates: [String: HarnessSessionViewState] = [:]
  var rewindSelection: HarnessRewindSelection?
  var rewindSubmission: HarnessRewindSubmission?
  private(set) var displayedStreamRevision = 0

  var displayedItems: [HarnessStreamItem] = []
  var displayedTurnAnchorIDs: [String] = []
  var breadcrumbs: [HarnessBreadcrumbCrumb] = []
  private(set) var liveActivity: HarnessStreamLiveActivity = .hidden
  private(set) var showsComposerLiveStatus = false
  private(set) var isDisplayedStreaming = false
  private(set) var isComposerExpandedDuringInquiry = false
  private(set) var displayedContextUsage: HarnessContextUsage?
  var workingLocation: HarnessWorkingLocation?
  var fileReferenceScope = HarnessFileReferenceScope()

  @ObservationIgnored var liveProgressById: [String: HarnessSessionLiveProgress] = [:]
  @ObservationIgnored var scrollTrackers: [String: HarnessSessionScrollTracker] = [:]
  @ObservationIgnored var committedMarkdownCache = HarnessBoundedCache<
    String, [HarnessMarkdownBlock]
  >(limit: 256)
  @ObservationIgnored var committedDiffCache = HarnessBoundedCache<
    HarnessDiffCacheKey, HarnessDiffResult
  >(limit: 128)
  @ObservationIgnored var currentSessionMarkdownReuse: [String: [HarnessMarkdownBlock]] = [:]
  @ObservationIgnored var currentSessionDiffReuse: [HarnessDiffCacheKey: HarnessDiffResult] = [:]
  @ObservationIgnored var pendingMarkdownSlot: (text: String, blocks: [HarnessMarkdownBlock])?
  @ObservationIgnored let codeHighlightStore = HarnessCodeHighlightStore()
  @ObservationIgnored let fileReferenceStore: HarnessFileReferenceStore
  @ObservationIgnored var committedProjection = HarnessStreamEntryMapper.CommittedProjection.empty
  @ObservationIgnored var pendingProjection = HarnessStreamEntryMapper.PendingProjection.empty
  @ObservationIgnored var lastProjectedPendingEntries: [HarnessPendingEntry]?
  @ObservationIgnored var streamingMessageItemId: String?
  @ObservationIgnored var serialCounter: UInt64 = 0
  @ObservationIgnored var lastLiveActivityShowsInline = false
  @ObservationIgnored var lastSyncedScreenMode: HarnessStreamScreenMode = .statePanel(.dormant)
  @ObservationIgnored var lastSyncedHadBanner = false
  @ObservationIgnored var inFlightInput: HarnessInFlightInput?
  @ObservationIgnored var displayedRewindIndex: Int?
  @ObservationIgnored var rewindRedrawTask: Task<Void, Never>?
  @ObservationIgnored let rewindConfirmGuard = HarnessConfirmGuard()

  var activeDisplayedSessionId: String { inspectedSessionId ?? rootSessionId }

  var hasActiveInquiry: Bool { isLive && !inquiries.isEmpty }

  var asksTrust: Bool { trustPrompt.request != nil }

  var hasDockPrompt: Bool { hasActiveInquiry || asksTrust }

  var isDraft: Bool { screenMode.isDraft }

  var popoverPlacement: HarnessPopoverPlacement { isDraft ? .below : .above }

  var canCompose: Bool {
    (isLive || isDraft || isFreshFailure) && !asksTrust && rewindSubmission == nil
  }

  var canInterrupt: Bool {
    (isLive && hasRunningTurn) || isFreshConnecting || rewindSubmission != nil
  }

  var canStop: Bool { canInterrupt || hasActiveInquiry }

  var acceptsModelCommand: Bool { !hasActiveInquiry && !isRewinding }

  var acceptsConversationControls: Bool { canCompose && acceptsModelCommand }

  var showsComposerInput: Bool { !hasActiveInquiry || isComposerExpandedDuringInquiry }

  var showsQueuedInputs: Bool { isLive && !queuedHumanInputs.isEmpty }

  var previewNow: Date? { previewSource?.previewNow }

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
    fileReferenceStore = HarnessFileReferenceStore()
    self.stash = body.stash
    self.actions = actions
    self.localization = localization
    self.usageStore = usageStore
    inquiryDock.attach(stream: self)
    trustPrompt.attach(stream: self)
    composer.attach(stream: self)
    search.attach(stream: self)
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
    fileReferenceStore = preview.fileReferenceStore
    self.stash = HarnessStash()
    self.actions = actions
    self.localization = localization
    self.usageStore = usageStore
    inquiryDock.attach(stream: self)
    trustPrompt.attach(stream: self)
    composer.attach(stream: self)
    search.attach(stream: self)
    bindFocusCoordinator()
    stash.load(preview.stashItems)
    reloadAll()
  }

  func attach(to hostView: HarnessTabHostView) { self.hostView = hostView }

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

  func inspectSession(_ sessionId: String?) {
    guard !isRewinding else { return }
    let normalized = sessionId == rootSessionId ? nil : sessionId
    if let normalized, !sessions.contains(where: { $0.id == normalized }) { return }
    guard inspectedSessionId != normalized else { return }
    applyDisplayedSessionSwitch(to: normalized)
    rebuildDisplayedSession()
    actions.onStreamStateChanged()
  }

  func isLogExpanded(_ logId: String, in sessionId: String? = nil) -> Bool {
    let sid = sessionId ?? activeDisplayedSessionId
    return sessionStates[sid]?.expandedOverrides[logId] ?? expandAllLogs
  }

  func toggleLogExpanded(_ logId: String, in sessionId: String? = nil) {
    let sid = sessionId ?? activeDisplayedSessionId
    if sid == activeDisplayedSessionId {
      hostView?.clearHoveredLink()
    }
    var state = sessionStates[sid] ?? HarnessSessionViewState()
    let current = state.expandedOverrides[logId] ?? expandAllLogs
    if current, sid == activeDisplayedSessionId {
      evacuateOtherInStream(removing: .expanded(logId))
    }
    let expanding = !current
    state.expandedOverrides[logId] = expanding
    serialCounter &+= 1
    if expanding {
      state.scrollRequest = nil
      state.layoutSettleRequest = HarnessLayoutSettleRequest(kind: .expand, serial: serialCounter)
    } else {
      state.layoutSettleRequest = HarnessLayoutSettleRequest(kind: .collapse, serial: serialCounter)
    }
    sessionStates[sid] = state
    scrollTracker(for: sid).scrollLatch?.beginIntent(.layoutSettle(expanding ? .expand : .collapse))
  }

  func toggleExpandAllLogs() {
    guard screenMode.isStream else { return }
    hostView?.clearHoveredLink()
    if expandAllLogs {
      evacuateOtherInStream(removing: .allExpanded)
    }
    expandAllLogs.toggle()
    for sid in sessionStates.keys {
      sessionStates[sid]?.expandedOverrides.removeAll()
      sessionStates[sid]?.layoutSettleRequest = nil
    }
    let sid = activeDisplayedSessionId
    serialCounter &+= 1
    var state = sessionStates[sid] ?? HarnessSessionViewState()
    if expandAllLogs {
      state.scrollRequest = nil
      state.layoutSettleRequest = HarnessLayoutSettleRequest(kind: .expand, serial: serialCounter)
    } else {
      state.layoutSettleRequest = HarnessLayoutSettleRequest(kind: .collapse, serial: serialCounter)
    }
    sessionStates[sid] = state
    scrollTracker(for: sid).scrollLatch?.beginIntent(
      .layoutSettle(expandAllLogs ? .expand : .collapse))
  }

  @discardableResult
  func resetInspectedSessionIfMissing() -> Bool {
    if let sid = inspectedSessionId, !sessions.contains(where: { $0.id == sid }) {
      applyDisplayedSessionSwitch(to: nil)
      return true
    }
    return false
  }

  func restartDisplayedStream() {
    applyDisplayedSessionSwitch(to: nil)
    displayedStreamRevision &+= 1
    rebuildDisplayedSession()
    scrollToBottom(in: rootSessionId)
    actions.onStreamStateChanged()
  }

  private func applyDisplayedSessionSwitch(to normalized: String?) {
    hostView?.clearHoveredLink()
    evacuateOtherInStream(removing: .entireStream)
    let previousId = activeDisplayedSessionId
    scrollTracker(for: previousId).scrollLatch?.beginIntent(.streamReset)
    sessionStates[previousId]?.scrollRequest = nil
    clearLayoutSettleRequest(in: previousId)
    inspectedSessionId = normalized
    let nextId = activeDisplayedSessionId
    sessionStates[nextId]?.scrollRequest = nil
    clearLayoutSettleRequest(in: nextId)
    pendingMarkdownSlot = nil
    lastProjectedPendingEntries = nil
    clearCurrentSessionReuseTables()
    scrollTracker(for: nextId).resetForSessionSwitch()
    turnSpine.clearHighlight()
    search.sessionDidSwitch()
  }

  func evacuateOtherInStream(removing removal: HarnessStreamFocusRemoval) {
    focusCoordinator.evacuateOtherInStream(
      removing: removal,
      in: hostView,
      canCompose: canCompose,
      hasDockPrompt: hasDockPrompt,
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

  func setDisplayedContextUsage(_ usage: HarnessContextUsage?) {
    if displayedContextUsage != usage {
      displayedContextUsage = usage
    }
  }
}

extension HarnessStreamModel {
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
    if allowsAutoScrollOnAppear, !wasShowingInline, next.showsInline {
      autoScrollToBottomIfPinned(in: activeDisplayedSessionId)
    }
    syncComposerLiveStatus()
  }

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
