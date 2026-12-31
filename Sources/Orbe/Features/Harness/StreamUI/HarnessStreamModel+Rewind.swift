import AppKit

extension HarnessStreamModel {
  static var rewindRedrawDelay: TimeInterval { NSEvent.keyRepeatInterval + 0.03 }

  var isRewinding: Bool { rewindSelection != nil || rewindSubmission != nil }

  var rewindSettings: HarnessRewindSettings? {
    rewindSelection?.settings ?? rewindSubmission?.settings
  }

  var escapeOperation: HarnessComposerModel.EscapeOperation? {
    if hasActiveInquiry { return nil }
    if canInterrupt { return .interrupt }
    return canBeginRewind ? .rewind : nil
  }

  private var canBeginRewind: Bool {
    guard !isRewinding, !asksTrust, let hub = liveHub, hub.canRewind else { return false }
    return hub.rootSession.transcript.committed.contains(where: \.isRewindPoint)
  }

  private var hasEditedRewindText: Bool {
    rewindSelection.map { $0.point.text != composer.draft } ?? false
  }

  func beginRewind() {
    guard canBeginRewind, let hub = liveHub, let body = boundBody,
      let last = HarnessRewindSelection.last(in: hub.sessionHistories)
    else { return }
    focusCoordinator.composerTextView?.confirmComposition()
    composer.restoreDraftFromInputHistory()
    composer.flushPendingDraftForPersistence()
    body.beginRewind(holding: composer.draft)
    selectRewind(last)
    syncRuntimeSnapshot()
    focusComposer()
    rewindConfirmGuard.arm()
  }

  func handleRewindMoveCommand(
    _ command: MessageTextView.KeyCommand, isRepeat: Bool
  ) -> Bool {
    guard !hasEditedRewindText else { return false }
    stepRewind(command == .moveUp ? .previous : .next, isRepeat: isRepeat)
    return true
  }

  func stepRewind(_ direction: HarnessTurnDirection, isRepeat: Bool = false) {
    guard let current = rewindSelection, let hub = liveHub,
      let next = HarnessRewindSelection.at(
        position: current.position + (direction == .previous ? -1 : 1), in: hub.sessionHistories)
    else { return }
    stashReturnedRewindText()
    selectRewind(next, defersRedraw: isRepeat)
  }

  func cancelRewind() {
    stashReturnedRewindText()
    endRewind()
  }

  func abandonRewind() {
    if hasEditedRewindText { stash.add(composer.draft) }
    endRewind()
  }

  private func stashReturnedRewindText() {
    guard rewindSelection?.failure != nil, hasEditedRewindText else { return }
    stash.add(composer.draft)
  }

  private func endRewind() {
    guard rewindSelection != nil else { return }
    syncRuntimeSnapshot {
      rewindSelection = nil
      showRewoundStream()
    }
    if let draft = boundBody?.endRewind() { composer.loadPersistedDraft(draft) }
  }

  func abandonRewindIfUnavailable() {
    guard rewindSelection != nil, previewSource == nil, liveHub?.canRewind != true else { return }
    abandonRewind()
  }

  func submitRewind(_ text: String) -> Bool {
    guard !rewindConfirmGuard.isActive, let selection = rewindSelection, liveHub != nil,
      let body = boundBody
    else { return false }
    showRewoundStream()
    composer.clearAfterSubmit()
    clearTransientHandoffError()
    rewindSelection = nil
    displayedRewindIndex = nil
    body.submitRewind(
      HarnessRewindSubmission(
        entryIndex: selection.point.entryIndex, text: text, settings: selection.settings))
    scrollToBottom(in: rootSessionId)
    return true
  }

  func resumeRewind(
    from submission: HarnessRewindSubmission, failure: HarnessRewindFailure
  ) -> Bool {
    guard let hub = liveHub, hub.canRewind,
      var selection = HarnessRewindSelection.at(
        entryIndex: submission.entryIndex, in: hub.sessionHistories)
    else { return false }
    selection.failure = failure
    syncRuntimeSnapshot {
      rewindSubmission = nil
      rewindSelection = selection
      composer.replaceDraftWithoutCompletion(submission.text)
      showRewoundStream()
    }
    return true
  }

  func syncRewindSubmission() {
    let next = boundBody?.rewind?.submission
    guard rewindSubmission != next else { return }
    syncRuntimeSnapshot {
      rewindSubmission = next
      rebuildCommittedForDisplayedSession()
    }
  }

  func discardViewState(of sessionId: String, from count: Int) {
    if let overrides = sessionStates[sessionId]?.expandedOverrides {
      sessionStates[sessionId]?.expandedOverrides = overrides.filter { logId, _ in
        HarnessStreamEntryMapper.startEntryIndex(ofLogId: logId).map { $0 < count } ?? true
      }
    }
    guard sessionId == activeDisplayedSessionId else { return }
    turnSpine.clearHighlight()
    rebuildCommittedForDisplayedSession()
  }

  private func selectRewind(_ selection: HarnessRewindSelection, defersRedraw: Bool = false) {
    rewindSelection = selection
    composer.replaceDraftWithoutCompletion(selection.point.text)
    guard defersRedraw else { return showRewoundStream() }
    rewindRedrawTask?.cancel()
    rewindRedrawTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(Self.rewindRedrawDelay))
      guard !Task.isCancelled else { return }
      self?.showRewoundStream()
    }
  }

  private func showRewoundStream() {
    rewindRedrawTask?.cancel()
    rewindRedrawTask = nil
    let entryIndex = rewindSelection?.point.entryIndex
    guard displayedRewindIndex != entryIndex else { return }
    displayedRewindIndex = entryIndex
    restartDisplayedStream()
  }
}
