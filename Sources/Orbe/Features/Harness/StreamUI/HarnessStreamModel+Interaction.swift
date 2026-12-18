import AppKit
import SwiftUI

/// ハーネス画面のフォーカス操作・確認待ち中の予約入力展開・送信・会話中断＆回収復元・`u11` 入力挿入。
extension HarnessStreamModel {
  var canAcceptComposerInsertion: Bool { isLive }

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
    let wasLive: Bool
    let previousScreenMode: HarnessStreamScreenMode
    let hadInquiries: Bool
    let previousActiveInquiryId: String?
    let wasOtherAvailable: Bool
  }

  func captureRuntimeSyncBefore() -> RuntimeSyncBefore {
    RuntimeSyncBefore(
      wasLive: isLive,
      previousScreenMode: lastSyncedScreenMode,
      hadInquiries: !inquiryDock.inquiries.isEmpty,
      previousActiveInquiryId: inquiryDock.activeInquiryId,
      wasOtherAvailable: inquiryDock.isOtherInputAvailable
    )
  }

  func applyRuntimeFlagsAndChildModels() {
    if let preview = previewSource {
      isLive = preview.isLiveOverride ?? (screenMode.isStream && !screenMode.hasBanner)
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
      clearTransientHandoffError()
    }
    syncApprovalPolicyRuntimeFlags()
    inquiryDock.sync(inquiries: isLive ? inquiries : [])
    composer.sync(
      cwd: resolvedCwdPath(), isLive: isLive,
      hasRunningTurn: hasRunningTurn, hasInquiries: !inquiries.isEmpty)
  }

  func finishRuntimeSync(from before: RuntimeSyncBefore) {
    reconcileFocusAfterRuntimeSync(from: before)
    lastSyncedScreenMode = screenMode
    actions.onStreamStateChanged()
  }

  func syncRuntimeSnapshot() {
    let before = captureRuntimeSyncBefore()
    applyRuntimeFlagsAndChildModels()
    syncAllLiveProgress()
    rebuildLiveActivity()
    if screenMode.isStream {
      syncTurnSpine()
    }
    finishRuntimeSync(from: before)
  }

  private func reconcileFocusAfterRuntimeSync(from before: RuntimeSyncBefore) {
    let hostView = boundBody?.hostView
    if !before.previousScreenMode.isStream, screenMode.isStream {
      focusCoordinator.evacuateOtherInStatePanel(in: hostView)
    }
    if before.previousScreenMode.hasBanner, screenMode.isStream, !screenMode.hasBanner {
      focusCoordinator.evacuateOtherInBanner(
        in: hostView, isLive: isLive, hasActiveInquiry: hasActiveInquiry,
        showsComposerInput: showsComposerInput)
    }
    if !before.hadInquiries, !inquiryDock.inquiries.isEmpty {
      collapseComposerOnInquiryArrival(in: hostView)
    }
    if !before.wasLive, isLive {
      focusCoordinator.applyLiveLandingIfOwned(
        in: hostView,
        isLive: isLive,
        hasInquiries: !inquiries.isEmpty,
        isOtherInputAvailable: inquiryDock.isOtherInputAvailable,
        showsComposerInput: showsComposerInput
      )
    }
    if before.hadInquiries, inquiryDock.inquiries.isEmpty {
      updateComposerExpandedDuringInquiry(false)
      focusCoordinator.handleInquiriesEmptied(in: hostView, isLive: isLive)
    } else if isLive, before.hadInquiries, !inquiryDock.inquiries.isEmpty,
      inquiryDock.activeInquiryId != before.previousActiveInquiryId
        || (before.wasOtherAvailable && !inquiryDock.isOtherInputAvailable)
    {
      focusCoordinator.handleInquirySubtreeChanged(in: hostView)
    }
    if !isLive || !screenMode.isStream {
      focusCoordinator.evacuateToHostIfNeeded(in: hostView)
    }
  }

  /// 問い合わせ 0→1 到着時の入力欄の扱い。下書きが空かつ非変換なら畳み、入力欄に焦点があればホストへ
  /// 同期退避する（確認カードへは移さない）。下書き入力中・変換中は展開を保って作業を妨げない。
  private func collapseComposerOnInquiryArrival(in hostView: HarnessTabHostView?) {
    if composer.draft.isEmpty, !composer.isComposing {
      focusCoordinator.evacuateComposerToHostOnInquiryArrival(in: hostView)
      updateComposerExpandedDuringInquiry(false)
    } else {
      updateComposerExpandedDuringInquiry(true)
    }
  }

  /// 確認待ち中の予約入力欄を開閉する。閉じるときは入力欄の焦点を確認カードへ同期退避してからアンマウントし、
  /// 開くときに `focus` なら入力欄のマウントを待って着地させる。
  func setComposerExpandedDuringInquiry(_ expanded: Bool, focus: Bool = false) {
    guard hasActiveInquiry else { return }
    let hostView = boundBody?.hostView
    if expanded {
      updateComposerExpandedDuringInquiry(true)
      if focus {
        focusCoordinator.requestComposerFocus(in: hostView)
      }
    } else {
      focusCoordinator.evacuateComposerToDockOnManualCollapse(in: hostView)
      updateComposerExpandedDuringInquiry(false)
    }
  }

  func syncFirstResponder(_ responder: NSResponder?) {
    focusCoordinator.sync(firstResponder: responder)
  }

  func resolveFocusTarget() -> NSResponder? {
    focusCoordinator.resolveFocusTarget(
      isLive: isLive,
      hasInquiries: !inquiries.isEmpty,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable,
      showsComposerInput: showsComposerInput
    )
  }

  /// 入力欄へ移る。確認待ちで畳んでいれば展開し、マウントを待って着地させる。
  func focusComposer() {
    if hasActiveInquiry {
      updateComposerExpandedDuringInquiry(true)
    }
    focusCoordinator.requestComposerFocus(in: boundBody?.hostView)
  }

  func focusInquiryDock() {
    guard isLive, !inquiries.isEmpty else { return }
    focusCoordinator.focusInquiryDock(in: boundBody?.hostView)
  }

  func focusDockOther() {
    guard isLive, !inquiries.isEmpty else { return }
    focusCoordinator.focusDockOther(in: boundBody?.hostView)
  }

  func handleComposerTextViewAttached() {
    let hostView = boundBody?.hostView
    focusCoordinator.applyPendingComposerFocusIfOwned(
      in: hostView, isLive: isLive, showsComposerInput: showsComposerInput)
    focusCoordinator.applyLiveLandingIfOwned(
      in: hostView,
      isLive: isLive,
      hasInquiries: !inquiries.isEmpty,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable,
      showsComposerInput: showsComposerInput
    )
  }

  func handleDockFocusViewAttached() {
    focusCoordinator.applyPendingDockFocusIfOwned(
      in: boundBody?.hostView,
      isLive: isLive,
      hasInquiries: !inquiries.isEmpty,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable
    )
  }

  func handleDockOtherTextViewAttached() {
    focusCoordinator.applyPendingDockOtherFocusIfOwned(
      in: boundBody?.hostView,
      isLive: isLive,
      hasInquiries: !inquiries.isEmpty,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable
    )
  }

  func openModelPalette() {
    guard isLive else { return }
    clearTransientHandoffError()
    actions.onOpenModelPalette()
  }

  func openSessionsPalette() {
    guard !sessions.isEmpty else { return }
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

  func submitComposer() {
    focusCoordinator.composerTextView?.confirmComposition()
    guard isLive, let hub = liveHub else { return }
    let raw = composer.draft
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }

    if trimmed == "/model" {
      composer.clearAfterSubmit()
      openModelPalette()
      return
    }
    composer.clearAfterSubmit()
    clearTransientHandoffError()
    hub.submitHuman(raw)
    if inspectedSessionId != nil {
      inspectSession(nil)
    }
    scrollToBottom(in: rootSessionId)
  }

  func interruptConversation() {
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
    guard previewSource != nil, hasRunningTurn || !inquiries.isEmpty else { return }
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

  private func scrollToBottom(in sessionId: String) {
    if let tailId = displayedItems.last?.id {
      let tracker = scrollTracker(for: sessionId)
      tracker.isPinnedToBottom = true
      tracker.lastJumpedTurnIndex = nil
      requestScroll(to: tailId, anchor: .bottom, animated: false, in: sessionId)
      syncActiveTurnIndex()
    }
  }
}
