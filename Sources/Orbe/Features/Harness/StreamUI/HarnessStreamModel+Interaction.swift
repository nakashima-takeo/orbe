import AppKit
import SwiftUI

/// ハーネス画面の単一関門キー裁定・フォーカス操作・送信・会話中断＆回収復元・`u11` 入力挿入。
extension HarnessStreamModel {
  var canAcceptComposerInsertion: Bool { isLive }

  func cancelBackgroundWork() {
    composer.cancelBackgroundWork()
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
      isModelSwitching = hub.isModelSwitching
      queuedHumanInputs = hub.queuedHumanInputs
    } else {
      isLive = false
      hasRunningTurn = false
      isModelSwitching = false
      queuedHumanInputs = []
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
    finishRuntimeSync(from: before)
  }

  private func reconcileFocusAfterRuntimeSync(from before: RuntimeSyncBefore) {
    let hostView = boundBody?.hostView
    if !before.previousScreenMode.isStream, screenMode.isStream {
      focusCoordinator.evacuateOtherInStatePanel(in: hostView)
    }
    if before.previousScreenMode.hasBanner, screenMode.isStream, !screenMode.hasBanner {
      focusCoordinator.evacuateOtherInBanner(in: hostView, isLive: isLive)
    }
    if !before.wasLive, isLive {
      focusCoordinator.applyLiveLandingIfOwned(
        in: hostView,
        isLive: isLive,
        hasInquiries: !inquiries.isEmpty,
        isOtherInputAvailable: inquiryDock.isOtherInputAvailable
      )
    }
    if before.hadInquiries, inquiryDock.inquiries.isEmpty {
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

  func syncFirstResponder(_ responder: NSResponder?) {
    focusCoordinator.sync(firstResponder: responder)
  }

  func resolveFocusTarget() -> NSResponder? {
    focusCoordinator.resolveFocusTarget(
      isLive: isLive,
      hasInquiries: !inquiries.isEmpty,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable
    )
  }

  func focusComposer() {
    focusCoordinator.focusComposer(in: boundBody?.hostView)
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
    focusCoordinator.applyLiveLandingIfOwned(
      in: boundBody?.hostView,
      isLive: isLive,
      hasInquiries: !inquiries.isEmpty,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable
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
    actions.onOpenModelPalette()
  }

  func openSessionsPalette() {
    guard !sessions.isEmpty else { return }
    actions.onOpenSessionsPalette()
  }

  /// プレビュー・スナップショット向けにライブ稼働・切替中・送信待ち状態を設定する。
  func configurePreviewInteraction(
    isLive: Bool? = nil,
    hasRunningTurn: Bool = false,
    isModelSwitching: Bool = false,
    approvalPolicy: HarnessApprovalPolicy? = nil,
    isApprovalPolicySwitching: Bool = false,
    queuedHumanInputs: [String] = []
  ) {
    guard var source = previewSource else { return }
    source.isLiveOverride = isLive
    source.hasRunningTurn = hasRunningTurn
    source.isModelSwitching = isModelSwitching
    if let approvalPolicy { source.approvalPolicy = approvalPolicy }
    source.isApprovalPolicySwitching = isApprovalPolicySwitching
    source.queuedHumanInputs = queuedHumanInputs
    previewSource = source
    syncRuntimeSnapshot()
  }

  /// 主窓 `OrbeWindow.sendEvent` 単一関門から届く非変換時 `.keyDown` を優先順に一元裁定する。
  func handleLocalKeyDown(_ event: NSEvent) -> Bool {
    if let streamAction = HarnessStreamKeyAction.localKeyDown(for: event) {
      composer.disarmInterrupt()
      performKeyAction(streamAction)
      return true
    }

    let responder = focusCoordinator.responderKind(for: event, in: boundBody?.hostView)

    if let controlKey = HarnessStreamKeyAction.localControlKey(for: event) {
      switch controlKey {
      case .escape:
        return handleEscapeKey(event, responder: responder)
      case .controlC:
        return handleControlCKey(event, responder: responder)
      case .tab:
        return handleTabKey(forward: true, responder: responder)
      case .backtab:
        return handleTabKey(forward: false, responder: responder)
      }
    }

    if responder == .dock {
      if let dockKey = HarnessStreamKeyAction.dockKey(for: event) {
        inquiryDock.handleDockKey(dockKey, isRepeat: event.isARepeat)
      }
      return true
    }

    if composer.isInterruptArmed {
      composer.disarmInterrupt()
    }
    return false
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
    hub.submitHuman(raw)
    if inspectedSessionId != nil {
      inspectSession(nil)
    }
    scrollToBottom(in: rootSessionId)
  }

  func interruptConversation() {
    if let hub = liveHub {
      guard hub.hasRunningTurn || !hub.inquiries.isEmpty else { return }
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
    focusCoordinator.composerTextView?.confirmComposition()
    composer.insertPrefix(text)
    focusCoordinator.preferComposer()
    focusCoordinator.applyFocusIfOwned(focusCoordinator.composerTextView, in: boundBody?.hostView)
  }

  // MARK: - Private Key Handlers

  private func isSlashPopupActive(for responder: HarnessFocusCoordinator.ResponderKind) -> Bool {
    isLive && composer.isSlashPopupOpen && responder == .composer
  }

  private func handleEscapeKey(
    _ event: NSEvent,
    responder: HarnessFocusCoordinator.ResponderKind
  ) -> Bool {
    if event.isARepeat { return true }
    if isSlashPopupActive(for: responder) {
      composer.dismissSlashPopup()
      return true
    }
    if responder == .dockOther {
      focusInquiryDock()
      return true
    }
    if responder == .dock {
      focusComposer()
      return true
    }
    if isLive, inquiries.isEmpty, hasRunningTurn {
      if composer.handleInterruptEscape() {
        interruptConversation()
      }
      return true
    }
    return true
  }

  private func handleControlCKey(
    _ event: NSEvent,
    responder: HarnessFocusCoordinator.ResponderKind
  ) -> Bool {
    if event.isARepeat { return true }
    guard isLive, !isSlashPopupActive(for: responder), inquiries.isEmpty, hasRunningTurn else {
      return false
    }
    switch responder {
    case .composer:
      guard (focusCoordinator.composerTextView?.selectedRange().length ?? 0) == 0 else {
        return false
      }
      interruptConversation()
      return true
    case .host:
      interruptConversation()
      return true
    case .dock, .dockOther, .other:
      return false
    }
  }

  private func handleTabKey(
    forward: Bool,
    responder: HarnessFocusCoordinator.ResponderKind
  ) -> Bool {
    let delta = forward ? 1 : -1
    switch responder {
    case .composer:
      if composer.isSlashPopupOpen {
        composer.completeSlashSelection(via: .tab)
      } else if isLive, !inquiries.isEmpty {
        focusInquiryDock()
      }
      return true
    case .dock:
      if inquiries.count > 1 {
        inquiryDock.cycleInquiry(delta: delta)
      } else if inquiries.count == 1 {
        focusComposer()
      }
      return true
    case .dockOther:
      if inquiries.count > 1 {
        inquiryDock.cycleInquiry(delta: delta)
      }
      focusInquiryDock()
      return true
    case .host, .other:
      if isLive, !inquiries.isEmpty {
        focusInquiryDock()
      } else if isLive {
        focusComposer()
      }
      return true
    }
  }

  private func scrollToBottom(in sessionId: String) {
    let tailId = displayedPendingItems.last?.id ?? displayedCommittedItems.last?.id
    if let tailId {
      let tracker = scrollTracker(for: sessionId)
      tracker.isPinnedToBottom = true
      tracker.lastJumpedTurnIndex = nil
      requestScroll(to: tailId, anchor: .bottom, animated: false, in: sessionId)
    }
  }
}
