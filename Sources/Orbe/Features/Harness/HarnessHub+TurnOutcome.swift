import Foundation

extension HarnessHub {
  func onSessionTurnEnded(_ session: HarnessSession, result: HarnessTurnResult) {
    guard !closing else { return }
    if session.isRoot { pendingAgyRetry = nil }
    var recoveredInputs: [HarnessDelivery] = []
    withDatabaseBatch {
      var shouldMarkUnread = false
      switch result {
      case .completed(let meta):
        shouldMarkUnread = handleTurnCompleted(session, meta: meta)
      case .cancelled(let cause):
        releaseRecoveryWait(session)
        let inputs = session.transcript.committed.interruptedInputs
        session.appendCommitted(.outcome(.cancelled(cause: cause, waits: session.waits)))
        if cause == .modelSwitchFailed {
          session.enqueue(
            delivery: HarnessMessages.notice(cause: cause, inputs: inputs), answers: nil,
            startsTurn: false)
        }
      case .failed(let failure):
        (shouldMarkUnread, recoveredInputs) = handleTurnFailed(session, failure: failure)
      }
      if let position = session.connection?.contextPosition {
        session.appendCommitted(.contextPosition(position))
      }
      if detectParentWaitDeadlockIfNeeded() {
        shouldMarkUnread = true
      }
      if shouldMarkUnread {
        setUnreadCompletion(true)
      }
    }
    if !recoveredInputs.isEmpty { notify(.recoveredInput(recoveredInputs)) }
    if session.isRoot, case .completed = result, session.waits.isEmpty, !session.hasStartingInbox {
      emitHook(.stop, for: session)
    }
    emitTurnEndedUsageSignal(session, result: result)
  }

  func onChildConnectFailed(_ session: HarnessSession, reason: String) {
    guard !closing, let parent = session.parent else { return }
    withDatabaseBatch {
      quiesceSubtree(root: session)
      reportChildFailure(
        session,
        parent: parent,
        reason: reason,
        lastMessage: session.takeHeldReportsOnly()
      )
      if detectParentWaitDeadlockIfNeeded() {
        setUnreadCompletion(true)
      }
    }
  }

  private func detectParentWaitDeadlockIfNeeded() -> Bool {
    let waiting = deadlockedChildIds
    guard !waiting.isEmpty, !rootSession.awaitsInputAfterFailedSwitch else { return false }
    rootSession.appendCommitted(.deadlock(waitingChildren: waiting))
    return true
  }

  private func handleTurnCompleted(_ session: HarnessSession, meta: HarnessTurnMeta) -> Bool {
    closeOpenGroups(for: session)
    guard let parent = session.parent else {
      session.appendCommitted(
        .outcome(.completed(waits: session.waits, reportedTo: nil, held: false, meta: meta))
      )
      return session.waits.isEmpty && !session.hasStartingInbox
    }
    if !session.waits.isEmpty {
      session.appendCommitted(
        .outcome(.completed(waits: session.waits, reportedTo: nil, held: false, meta: meta))
      )
      return false
    }
    if session.hasStartingInbox {
      let message = session.transcript.finalMessage()
      if !message.isEmpty { session.appendHeldReport(message) }
      session.appendCommitted(
        .outcome(.completed(waits: [], reportedTo: nil, held: true, meta: meta)))
      return false
    }
    let body = session.takeJoinedReportBody()
    session.appendCommitted(
      .outcome(.completed(waits: [], reportedTo: parent.id, held: false, meta: meta)))
    let delivery = HarnessMessages.childDone(
      childId: session.id,
      agent: session.agent,
      body: body,
      group: groupTracker.groupName(forChild: session.id)
    )
    deliverChildReport(child: session, parent: parent, delivery: delivery)
    return false
  }

  private func handleTurnFailed(
    _ session: HarnessSession, failure: HarnessTurnFailure
  ) -> (Bool, [HarnessDelivery]) {
    var exhausted: (detail: HarnessFallbackExhaustedDetail, phase: HarnessFallbackPhase)?
    if case .fallbackExhausted(let detail, let phase) = failure.kind {
      exhausted = (detail, phase)
    }
    guard let parent = session.parent else {
      closeOpenGroups(for: session)
      let inputs = session.transcript.committed.interruptedInputs
      session.appendCommitted(
        .outcome(
          .failed(
            reason: failure.message, waits: session.waits, fallbackExhausted: exhausted?.detail)))
      var recovered: [HarnessDelivery] = []
      let isQuotaFailure: Bool
      if case .quotaExceeded = failure.kind {
        isQuotaFailure = true
      } else {
        isQuotaFailure = false
      }
      if exhausted != nil || isQuotaFailure, !hasInputReservedForNextTurnModel(session) {
        recovered = session.takeHumanInputsDemotingOthers()
        if session.waits.isEmpty, !session.hasStartingInbox {
          session.activityStartedAt = nil
        }
      }
      if let exhausted {
        if let notice = HarnessMessages.exhaustionNotice(inputs: inputs) {
          session.enqueue(delivery: notice, answers: nil, startsTurn: false)
        }
        recordStoppedRetry(phase: exhausted.phase)
        showRootExhaustedStopBanner(exhausted.detail)
      } else if isQuotaFailure {
        recordStoppedRetry(phase: .launch)
      }
      return (session.waits.isEmpty && !session.hasStartingInbox, recovered)
    }
    quiesceSubtree(root: session)
    reportChildFailure(
      session,
      parent: parent,
      reason: failure.message,
      lastMessage: session.takeJoinedReportBody(),
      fallbackExhausted: exhausted?.detail
    )
    return (false, [])
  }

  func failChildWithoutTurn(
    _ session: HarnessSession,
    reason: String,
    fallbackExhausted: HarnessFallbackExhaustedDetail?
  ) {
    guard !closing, let parent = session.parent else { return }
    withDatabaseBatch {
      quiesceSubtree(root: session)
      reportChildFailure(
        session, parent: parent, reason: reason, lastMessage: session.takeHeldReportsOnly(),
        fallbackExhausted: fallbackExhausted)
      if detectParentWaitDeadlockIfNeeded() {
        setUnreadCompletion(true)
      }
    }
    notify(.sessionsChanged)
  }

  private func reportChildFailure(
    _ session: HarnessSession,
    parent: HarnessSession,
    reason: String,
    lastMessage: String?,
    fallbackExhausted: HarnessFallbackExhaustedDetail? = nil
  ) {
    session.appendCommitted(
      .outcome(.failed(reason: reason, waits: [], fallbackExhausted: fallbackExhausted)))
    let normalized = lastMessage.flatMap { $0.isEmpty ? nil : $0 }
    let delivery = HarnessMessages.childFailed(
      childId: session.id,
      agent: session.agent,
      reason: reason,
      lastMessage: normalized,
      group: groupTracker.groupName(forChild: session.id)
    )
    deliverChildReport(child: session, parent: parent, delivery: delivery)
  }
}
