import AppKit
import SwiftUI

extension HarnessStreamModel {
  func bindFocusCoordinator() {
    focusCoordinator.onActiveFocusChange = { [weak self] previous, next in
      guard let self else { return }
      self.composer.setComposerFocused(next == .composer)
      self.search.bar.focused = next == .search
      if next == .dock, previous != .dock {
        self.armDockConfirmGuard()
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

  func armDockConfirmGuard() {
    if asksTrust { trustPrompt.confirmGuard.arm() }
    if hasActiveInquiry { inquiryDock.confirmGuard.arm() }
  }

  func cancelBackgroundWork() {
    composer.cancelBackgroundWork()
    turnSpine.cancelBackgroundWork()
    search.cancelBackgroundWork()
    codeHighlightStore.cancelAll()
    fileReferenceStore.cancelAll()
    disposeScrollLatches()
  }

  func resolvedCwdPath() -> String {
    if let preview = previewSource {
      return preview.cwd
    }
    guard let body = boundBody else { return "" }
    switch body.binding {
    case .live(let hub): return hub.cwd
    case .saved(let saved, _), .awaitingJob(let saved): return saved.cwd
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
    let askedTrust: Bool
  }

  func captureRuntimeSyncBefore() -> RuntimeSyncBefore {
    RuntimeSyncBefore(
      wasCanCompose: canCompose,
      previousScreenMode: lastSyncedScreenMode,
      hadBanner: lastSyncedHadBanner,
      hadInquiries: !inquiryDock.inquiries.isEmpty,
      previousActiveInquiryId: inquiryDock.activeInquiryId,
      wasOtherAvailable: inquiryDock.isOtherInputAvailable,
      askedTrust: asksTrust
    )
  }

  func applyRuntimeFlagsAndChildModels() {
    if let preview = previewSource {
      isLive =
        preview.isLiveOverride
        ?? (screenMode.isStream && !screenMode.hasBanner && !preview.isFreshConnecting
          && !asksTrust)
      hasRunningTurn = preview.hasRunningTurn
      queuesHumanInput = preview.queuesHumanInput
      isModelSwitching = preview.isModelSwitching
      nextTurnModel = preview.nextTurnModel
      queuedHumanInputs = preview.queuedHumanInputs
      acceptsSteering = isLive && preview.acceptsSteering
    } else if let hub = liveHub {
      isLive = true
      hasRunningTurn = hub.hasRunningTurn
      queuesHumanInput = hub.queuesHumanInput
      isModelSwitching = hub.isModelSwitching || hub.isParentHandoffInProgress
      nextTurnModel = hub.nextTurnModel
      queuedHumanInputs = boundBody?.queuedInputs ?? []
      acceptsSteering = hub.acceptsSteering
    } else {
      isLive = false
      hasRunningTurn = false
      queuesHumanInput = false
      isModelSwitching = false
      nextTurnModel = nil
      queuedHumanInputs = []
      acceptsSteering = false
      transientHandoffError = nil
    }
    syncApprovalPolicyRuntimeFlags()
    syncEffort()
    inquiryDock.sync(inquiries: isLive ? inquiries : [])
    composer.sync(
      cwd: resolvedCwdPath(), canCompose: canCompose, escapeOperation: escapeOperation,
      acceptsModelCommand: acceptsModelCommand)
  }

  func finishRuntimeSync(from before: RuntimeSyncBefore) {
    reconcileFocusAfterRuntimeSync(from: before)
    lastSyncedScreenMode = screenMode
    lastSyncedHadBanner = displayedBanner != nil
    actions.onStreamStateChanged()
  }

  func syncRuntimeSnapshot(
    allowsLiveAppearAutoScroll: Bool = true, applying change: () -> Void = {}
  ) {
    let before = captureRuntimeSyncBefore()
    change()
    applyRuntimeFlagsAndChildModels()
    syncAllLiveProgress()
    rebuildLiveActivity(allowsAutoScrollOnAppear: allowsLiveAppearAutoScroll)
    if screenMode.isStream {
      syncTurnSpine()
    }
    finishRuntimeSync(from: before)
  }

  private func reconcileFocusAfterRuntimeSync(from before: RuntimeSyncBefore) {
    if before.previousScreenMode != screenMode || before.hadBanner != (displayedBanner != nil) {
      hostView?.clearHoveredLink()
    }
    if before.previousScreenMode.isStatePanel, !screenMode.isStatePanel {
      focusCoordinator.evacuateOtherInStatePanel(in: hostView)
    }
    if before.hadBanner, displayedBanner == nil {
      focusCoordinator.evacuateOtherInBanner(
        in: hostView, canCompose: canCompose, hasDockPrompt: hasDockPrompt,
        showsComposerInput: showsComposerInput)
    }
    if before.previousScreenMode.isStream, !screenMode.isStream {
      evacuateOtherInStream(removing: .entireStream)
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
      focusCoordinator.handleDockPromptDismissed(in: hostView, canCompose: canCompose)
    } else if isLive, before.hadInquiries, !inquiryDock.inquiries.isEmpty,
      inquiryDock.activeInquiryId != before.previousActiveInquiryId
        || (before.wasOtherAvailable && !inquiryDock.isOtherInputAvailable)
    {
      focusCoordinator.handleInquirySubtreeChanged(in: hostView)
    }
    reconcileTrustPromptFocus(askedBefore: before.askedTrust, in: hostView)
    if !canCompose, !asksTrust {
      focusCoordinator.evacuateToHostIfNeeded(in: hostView)
    }
  }

  private func reconcileTrustPromptFocus(askedBefore: Bool, in hostView: HarnessTabHostView?) {
    guard askedBefore != asksTrust else { return }
    if asksTrust {
      focusCoordinator.landOnDockPrompt(in: hostView)
    } else {
      focusCoordinator.handleDockPromptDismissed(in: hostView, canCompose: canCompose)
    }
  }

  private func handleInquiryArrival(in hostView: HarnessTabHostView?) {
    let returnSendsQueuedInput =
      nextSendableQueuedInput != nil
      && (focusCoordinator.activeFocus == .composer || activePopoverKind == .queue)
    if !composer.draft.isEmpty || composer.isComposing || returnSendsQueuedInput {
      updateComposerExpandedDuringInquiry(true)
      return
    }
    if HarnessFocusCoordinator.hasActiveHarnessTextSelection(in: hostView)
      || focusCoordinator.holdsSearchFocus(in: hostView)
    {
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

  func collapseEmptyComposerIfNeeded(movingToOther: Bool) {
    guard hasActiveInquiry, isComposerExpandedDuringInquiry,
      composer.draft.isEmpty, !composer.isComposing
    else { return }
    focusCoordinator.evacuateComposerForInquiryCollapse(
      movingToOther: movingToOther, in: hostView)
    updateComposerExpandedDuringInquiry(false)
  }

  func focusResolutionContext() -> HarnessFocusCoordinator.FocusResolutionContext {
    HarnessFocusCoordinator.FocusResolutionContext(
      canCompose: canCompose,
      hasDockPrompt: hasDockPrompt,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable,
      showsComposerInput: showsComposerInput,
      isComposerDraftEmpty: composer.draft.isEmpty,
      isComposerComposing: composer.isComposing,
      hasActiveHarnessTextSelection: !focusCoordinator.holdsSearchFocus(in: hostView)
        && HarnessFocusCoordinator.hasActiveHarnessTextSelection(in: hostView)
    )
  }

  func syncFirstResponder(_ responder: NSResponder?) {
    focusCoordinator.sync(firstResponder: responder)
  }

  func resolveFocusTarget() -> NSResponder? {
    focusCoordinator.resolveFocusTarget(context: focusResolutionContext())
  }

  func focusComposer() {
    guard canCompose, showsComposerInput else { return }
    focusCoordinator.requestComposerFocus(in: hostView)
  }

  func canReceiveFileDrop(in window: NSWindow) -> Bool {
    canCompose && showsComposerInput && focusCoordinator.composerTextView?.window === window
  }

  func focusInquiryDock() {
    guard hasDockPrompt else { return }
    collapseEmptyComposerIfNeeded(movingToOther: false)
    focusCoordinator.focusInquiryDock(in: hostView)
  }

  func focusDockOther() {
    guard hasActiveInquiry else { return }
    collapseEmptyComposerIfNeeded(movingToOther: true)
    focusCoordinator.focusDockOther(in: hostView)
  }

  func handleComposerTextViewAttached() {
    focusCoordinator.applyPendingComposerFocusIfOwned(
      in: hostView, canCompose: canCompose, showsComposerInput: showsComposerInput)
    focusCoordinator.applyComposeLandingIfOwned(
      in: hostView,
      context: focusResolutionContext()
    )
  }

  func handleDockFocusViewAttached() {
    focusCoordinator.applyPendingDockFocusIfOwned(
      in: hostView,
      context: focusResolutionContext()
    )
  }

  func handleDockOtherTextViewAttached() {
    focusCoordinator.applyPendingDockOtherFocusIfOwned(
      in: hostView,
      hasDockPrompt: hasDockPrompt,
      isOtherInputAvailable: inquiryDock.isOtherInputAvailable
    )
  }

  func openModelPalette() {
    guard acceptsConversationControls else { return }
    clearTransientHandoffError()
    actions.onOpenModelPalette()
  }

  func openSessionsPalette() {
    guard !sessions.isEmpty, !hasDockPrompt, !isRewinding else { return }
    actions.onOpenSessionsPalette()
  }

  func handleComposerMoveCommand(_ command: MessageTextView.KeyCommand) -> Bool {
    if command == .moveRight { return openQueuePopoverFromEmptyComposer() }
    let textView = focusCoordinator.composerTextView
    if rewindSelection != nil, !composer.isSlashPopupOpen {
      return handleRewindMoveCommand(command, isRepeat: textView?.isRepeatingKey == true)
    }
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
    if sendsQueuedInputByReturn, let next = nextSendableQueuedInput {
      sendNow(next.id)
      return
    }
    submitComposer()
  }

  func submitComposer() {
    focusCoordinator.composerTextView?.confirmComposition()
    submit(.composer(composer.draft))
  }

  func flushComposerDraftForPersistence() {
    focusCoordinator.composerTextView?.confirmComposition()
    abandonRewind()
    composer.flushPendingDraftForPersistence()
  }

  func canSubmit(hasText: Bool, text: @autoclosure () -> String) -> Bool {
    canCompose && hasText && rewindSelection?.isRestorable != false
      && (acceptsModelCommand || HarnessSlashCommandParser.parseModelCommand(text()) == nil)
  }

  @discardableResult
  func submit(_ input: HarnessHumanInput) -> Bool {
    let hasText = !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    guard canSubmit(hasText: hasText, text: input.text) else { return false }
    if rewindSelection != nil { return submitRewind(input.text) }
    if HarnessSlashCommandParser.parseModelCommand(input.text) == .openPalette {
      consume(input)
      openModelPalette()
      return true
    }
    guard let hub = liveHub else {
      return isLive ? false : submitFresh(input)
    }
    consume(input)
    prepareToSendToRoot()
    hub.submitHuman(input.text)
    return true
  }

  func prepareToSendToRoot() {
    clearTransientHandoffError()
    if inspectedSessionId != nil { inspectSession(nil) }
    scrollToBottom(in: rootSessionId)
  }

  func consume(_ input: HarnessHumanInput) {
    switch input.origin {
    case .composer: composer.clearAfterSubmit()
    case .stash(let seq): stash.remove(seq: seq)
    }
  }

  func interruptConversation() {
    if rewindSubmission != nil {
      composer.disarmEscape()
      boundBody?.cancelRewindSubmission()
      return
    }
    if isFreshConnecting {
      composer.disarmEscape()
      actions.onCancelFreshConnect()
      return
    }
    if let hub = liveHub {
      guard hub.hasRunningTurn || !hub.inquiries.isEmpty else { return }
      interruptGeneration &+= 1
      composer.disarmEscape()
      restoreUndelivered(hub.interrupt())
      return
    }
    guard previewSource != nil, canStop else { return }
    composer.disarmEscape()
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
}
