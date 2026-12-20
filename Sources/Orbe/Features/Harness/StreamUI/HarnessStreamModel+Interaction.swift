import AppKit
import SwiftUI

/// ハーネス画面のフォーカス操作・確認待ち中の予約入力展開・送信・会話中断＆回収復元・`u11` 入力挿入。
extension HarnessStreamModel {
  var canAcceptComposerInsertion: Bool { canCompose }

  func bindFocusCoordinator() {
    focusCoordinator.onActiveFocusChange = { [weak self] previous, next in
      guard let self else { return }
      self.composer.setComposerFocused(next == .composer)
      if next == .dock, previous != .dock, self.hasActiveInquiry {
        self.inquiryDock.armConfirmGuard()
      }
      if next == .dock || next == .dockOther,
        self.hasActiveInquiry,
        self.isComposerExpandedDuringInquiry,
        self.composer.draft.isEmpty,
        !self.composer.isComposing
      {
        self.updateComposerExpandedDuringInquiry(false)
      }
    }
  }

  func cancelBackgroundWork() {
    composer.cancelBackgroundWork()
    turnSpine.cancelBackgroundWork()
  }

  func resolvedCwdPath() -> String {
    if let preview = previewSource {
      return preview.cwd
    }
    guard let body = boundBody else { return "" }
    switch body.binding {
    case .live(let hub): return hub.cwd
    case .saved(let saved, _): return saved.cwd
    case .failed: return body.lastFatalSnapshot?.cwd ?? body.cwd
    case .dormant, .fresh, .unavailable: return body.cwd
    }
  }

  struct RuntimeSyncBefore {
    let wasCanCompose: Bool
    let previousScreenMode: HarnessStreamScreenMode
    let hadBanner: Bool
    let hadInquiries: Bool
    let previousActiveInquiryId: String?
    let wasOtherAvailable: Bool
  }

  func captureRuntimeSyncBefore() -> RuntimeSyncBefore {
    RuntimeSyncBefore(
      wasCanCompose: canCompose,
      previousScreenMode: lastSyncedScreenMode,
      hadBanner: lastSyncedHadBanner,
      hadInquiries: !inquiryDock.inquiries.isEmpty,
      previousActiveInquiryId: inquiryDock.activeInquiryId,
      wasOtherAvailable: inquiryDock.isOtherInputAvailable
    )
  }

  func applyRuntimeFlagsAndChildModels() {
    if let preview = previewSource {
      isLive =
        preview.isLiveOverride
        ?? (screenMode.isStream && !screenMode.hasBanner && !preview.isFreshConnecting)
      hasRunningTurn = preview.hasRunningTurn
      isModelSwitching = preview.isModelSwitching
      queuedHumanInputs = preview.queuedHumanInputs
    } else if let hub = liveHub {
      isLive = true
      hasRunningTurn = hub.hasRunningTurn
      isModelSwitching = hub.isModelSwitching || hub.isParentHandoffInProgress
      queuedHumanInputs = hub.queuedHumanInputs
    } else {
      isLive = false
      hasRunningTurn = false
      isModelSwitching = false
      queuedHumanInputs = []
      transientHandoffError = nil
    }
    syncApprovalPolicyRuntimeFlags()
    inquiryDock.sync(inquiries: isLive ? inquiries : [])
    composer.sync(
      cwd: resolvedCwdPath(), canCompose: canCompose,
      canInterrupt: canInterrupt, hasInquiries: hasActiveInquiry)
  }

  func finishRuntimeSync(from before: RuntimeSyncBefore) {
    reconcileFocusAfterRuntimeSync(from: before)
    lastSyncedScreenMode = screenMode
    lastSyncedHadBanner = displayedBanner != nil
    actions.onStreamStateChanged()
  }

  func syncRuntimeSnapshot(allowsLiveAppearAutoScroll: Bool = true) {
    let before = captureRuntimeSyncBefore()
    applyRuntimeFlagsAndChildModels()
    syncAllLiveProgress()
    rebuildLiveActivity(allowsAutoScrollOnAppear: allowsLiveAppearAutoScroll)
    if screenMode.isStream {
      syncTurnSpine()
    }
    finishRuntimeSync(from: before)
  }

  /// 投影の更新で消える領域・入力可否の変化に合わせて焦点を調停する。
  private func reconcileFocusAfterRuntimeSync(from before: RuntimeSyncBefore) {
    let hostView = boundBody?.hostView
    if before.previousScreenMode.isStatePanel, !screenMode.isStatePanel {
      focusCoordinator.evacuateOtherInStatePanel(in: hostView)
    }
    if before.hadBanner, displayedBanner == nil {
      focusCoordinator.evacuateOtherInBanner(
        in: hostView, canCompose: canCompose, hasActiveInquiry: hasActiveInquiry,
        showsComposerInput: showsComposerInput)
    }
    if before.previousScreenMode.isStream, !screenMode.isStream {
      focusCoordinator.evacuateOtherInStream(
        in: hostView, canCompose: canCompose, hasActiveInquiry: hasActiveInquiry,
        showsComposerInput: showsComposerInput)
    }
    if !before.hadInquiries, !inquiryDock.inquiries.isEmpty {
      handleInquiryArrival(in: hostView)
    }
    if !before.wasCanCompose, canCompose {
      focusCoordinator.applyComposeLandingIfOwned(
        in: hostView,
        context: focusResolutionContext()
      )
    }
    if before.hadInquiries, inquiryDock.inquiries.isEmpty {
      updateComposerExpandedDuringInquiry(false)
      focusCoordinator.handleInquiriesEmptied(in: hostView, canCompose: canCompose)
    } else if isLive, before.hadInquiries, !inquiryDock.inquiries.isEmpty,
      inquiryDock.activeInquiryId != before.previousActiveInquiryId
        || (before.wasOtherAvailable && !inquiryDock.isOtherInputAvailable)
    {
      focusCoordinator.handleInquirySubtreeChanged(in: hostView)
    }
    if !canCompose {
      focusCoordinator.evacuateToHostIfNeeded(in: hostView)
    }
  }

  /// 問い合わせ 0→1 到着時の第 1 ガード。下書き・変換中は最小入力欄を維持し、テキスト選択中は選択を保護し、
  /// 空・非変換・非選択のときだけ確認カード単体へ畳んで自動着地（未マウント／オーバーレイ中は遅延着地）する。
  private func handleInquiryArrival(in hostView: HarnessTabHostView?) {
    if !composer.draft.isEmpty || composer.isComposing {
      updateComposerExpandedDuringInquiry(true)
      return
    }
    if HarnessFocusCoordinator.hasActiveHarnessTextSelection(in: hostView) {
      focusCoordinator.clearPendingAutoDockLanding()
      updateComposerExpandedDuringInquiry(false)
      return
    }
    focusCoordinator.evacuateComposerToHostOnInquiryArrival(in: hostView)
    updateComposerExpandedDuringInquiry(false)
    if let dock = focusCoordinator.dockFocusView, dock.window != nil,
      hostView?.ownsKeyRouting == true
    {
      focusCoordinator.focusInquiryDock(in: hostView)
    } else {
      focusCoordinator.markPendingAutoDockLanding()
    }
  }

  /// 確認待ち中に最小入力欄が空かつ非変換なら、遷移先（未マウントなら `dockFocusView ?? hostView`）へ
  /// 同期退避してから最小入力欄を畳む単一経路。
  func collapseEmptyComposerIfNeeded(movingToOther: Bool) {
    guard hasActiveInquiry, isComposerExpandedDuringInquiry,
      composer.draft.isEmpty, !composer.isComposing
    else { return }
    focusCoordinator.evacuateComposerForInquiryCollapse(
      movingToOther: movingToOther, in: boundBody?.hostView)
    updateComposerExpandedDuringInquiry(false)
  }

  func focusResolutionContext() -> HarnessFocusCoordinator.FocusResolutionContext {
    HarnessFocusCoordinator.FocusResolutionContext(
      canCompose: canCompose,
      hasActiveInquiry: hasActiveInquiry,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable,
      showsComposerInput: showsComposerInput,
      isComposerDraftEmpty: composer.draft.isEmpty,
      isComposerComposing: composer.isComposing,
      hasActiveHarnessTextSelection: HarnessFocusCoordinator.hasActiveHarnessTextSelection(
        in: boundBody?.hostView)
    )
  }

  func syncFirstResponder(_ responder: NSResponder?) {
    focusCoordinator.sync(firstResponder: responder)
  }

  func resolveFocusTarget() -> NSResponder? {
    focusCoordinator.resolveFocusTarget(context: focusResolutionContext())
  }

  /// 入力欄へ移る（確認待ち中に畳まれている状態からは展開しない）。
  func focusComposer() {
    guard canCompose, showsComposerInput else { return }
    focusCoordinator.requestComposerFocus(in: boundBody?.hostView)
  }

  func focusInquiryDock() {
    guard isLive, !inquiries.isEmpty else { return }
    collapseEmptyComposerIfNeeded(movingToOther: false)
    focusCoordinator.focusInquiryDock(in: boundBody?.hostView)
  }

  func focusDockOther() {
    guard isLive, !inquiries.isEmpty else { return }
    collapseEmptyComposerIfNeeded(movingToOther: true)
    focusCoordinator.focusDockOther(in: boundBody?.hostView)
  }

  func handleComposerTextViewAttached() {
    let hostView = boundBody?.hostView
    focusCoordinator.applyPendingComposerFocusIfOwned(
      in: hostView, canCompose: canCompose, showsComposerInput: showsComposerInput)
    focusCoordinator.applyComposeLandingIfOwned(
      in: hostView,
      context: focusResolutionContext()
    )
  }

  func handleDockFocusViewAttached() {
    focusCoordinator.applyPendingDockFocusIfOwned(
      in: boundBody?.hostView,
      context: focusResolutionContext()
    )
  }

  func handleDockOtherTextViewAttached() {
    focusCoordinator.applyPendingDockOtherFocusIfOwned(
      in: boundBody?.hostView,
      hasActiveInquiry: hasActiveInquiry,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable
    )
  }

  func openModelPalette() {
    guard canCompose, !hasActiveInquiry else { return }
    clearTransientHandoffError()
    actions.onOpenModelPalette()
  }

  func openSessionsPalette() {
    guard !sessions.isEmpty, !hasActiveInquiry else { return }
    actions.onOpenSessionsPalette()
  }

  func handleComposerMoveCommand(_ command: MessageTextView.KeyCommand) -> Bool {
    let textView = focusCoordinator.composerTextView
    let hasSelection = (textView?.selectedRange().length ?? 0) > 0
    let atFirstLine = textView?.isCaretAtFirstVisualLine ?? true
    return composer.handleMoveCommand(
      command,
      hasSelection: hasSelection,
      isAtFirstVisualLine: atFirstLine
    )
  }

  func handleComposerCommit() {
    if composer.isSlashPopupOpen {
      composer.completeSlashSelection(via: .enter)
      return
    }
    submitComposer()
  }

  /// 入力欄の単一の送信入口。ライブなら会話へ送り、ドラフト・初回失敗なら初回入力として接続を始める。
  func submitComposer() {
    focusCoordinator.composerTextView?.confirmComposition()
    guard canCompose else { return }
    let raw = composer.draft
    guard composer.hasSubmittableText else { return }
    if let modelCommand = HarnessSlashCommandParser.parseModelCommand(raw) {
      guard !hasActiveInquiry else { return }
      if modelCommand == .openPalette {
        composer.clearAfterSubmit()
        openModelPalette()
        return
      }
    }
    guard let hub = liveHub else {
      if !isLive { submitFreshComposer(raw: raw) }
      return
    }
    composer.clearAfterSubmit()
    clearTransientHandoffError()
    if inspectedSessionId != nil {
      inspectSession(nil)
    }
    scrollToBottom(in: rootSessionId)
    hub.submitHuman(raw)
  }

  func interruptConversation() {
    if isFreshConnecting {
      composer.disarmInterrupt()
      actions.onCancelFreshConnect()
      return
    }
    if let hub = liveHub {
      guard hub.hasRunningTurn || !hub.inquiries.isEmpty else { return }
      interruptGeneration &+= 1
      composer.disarmInterrupt()
      let recovered = hub.interrupt()
      if !recovered.isEmpty {
        let joined = recovered.map(\.shown).joined(separator: "\n")
        composer.restoreRecoveredInput(joined)
      }
      return
    }
    guard previewSource != nil, canStop else { return }
    composer.disarmInterrupt()
  }

  func submitInquiryAnswer(inquiryId: String, answer: HarnessInquiryAnswer) -> String? {
    guard let hub = liveHub else { return nil }
    do {
      try hub.answer(inquiryId: inquiryId, with: answer)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  /// `u11` スキル詳細の「入力欄へ挿入」から呼ばれる公開挿入口。
  func insertIntoComposer(_ text: String) {
    guard canAcceptComposerInsertion else { return }
    if hasActiveInquiry {
      updateComposerExpandedDuringInquiry(true)
    }
    focusCoordinator.composerTextView?.confirmComposition()
    composer.insertPrefix(text)
    focusCoordinator.requestComposerFocus(in: boundBody?.hostView)
  }

  /// コンポーザー上段の `↓ 最新へ` ボタンから最下部アンカーへ移動し、下端ピンを再有効化する。
  func jumpToBottom() {
    guard case .stream = screenMode else { return }
    let sid = activeDisplayedSessionId
    let tracker = scrollTracker(for: sid)
    tracker.isPinnedToBottom = true
    tracker.awaitsInitialBottomMeasurement = false
    tracker.pendingExpansionUnpin = false
    tracker.lastJumpedTurnIndex = nil
    requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: true, in: sid)
    syncActiveTurnIndex()
  }

  private func scrollToBottom(in sessionId: String) {
    let tracker = scrollTracker(for: sessionId)
    tracker.isPinnedToBottom = true
    tracker.awaitsInitialBottomMeasurement = false
    tracker.pendingExpansionUnpin = false
    tracker.lastJumpedTurnIndex = nil
    if tracker.isNearBottom == false {
      tracker.isNearBottom = nil
    }
    requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false, in: sessionId)
    if sessionId == activeDisplayedSessionId {
      syncActiveTurnIndex()
      syncComposerLiveStatus()
    }
  }
}
