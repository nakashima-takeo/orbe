import Foundation

extension HarnessHub {
  @discardableResult
  func interrupt() -> [HarnessDelivery] {
    guard !closing else { return [] }
    setUnreadCompletion(false)
    cancelPermissionHooks()
    var interruptedIds = Set<String>()
    var recoveredHumans: [HarnessDelivery] = []
    var removedInquiries = false

    for session in sessionList {
      session.cancelConnectionReplacement()
      session.cancelEffortQuery()
    }
    withDatabaseBatch {
      interruptedIds.formUnion(cancelActiveTurns(in: sessionList, cause: .interrupt))
      let deliveredWaitIds = releaseRecoveryWaits(in: sessionList)
      for session in sessionList { session.cancelReconnecting() }
      removedInquiries = inquiryQueue.closeAll(ending: .answered)
      recoveredHumans = partitionAllInboxes(recordingInterrupted: &interruptedIds)
      transferCollectedGroupReports(groupTracker.drainAll())
      transferHeldReports(for: sessionList.filter { !$0.isRoot })
      interruptedIds.formUnion(
        closeWaitsAndRecordInterrupt(in: sessionList, recordingAlso: deliveredWaitIds))
      for child in detachPendingUnconnectedChildren(matching: { _ in true }) {
        stopDetachedSessionAsync(child)
      }
      enqueueInterruptNoticesAndReconcile(in: sessionList, interruptedIds: interruptedIds)
    }

    if removedInquiries { notify(.inquiriesChanged) }
    notify(.sessionsChanged)
    return recoveredHumans
  }

  func prepareShutdown(inquiryEnding: RequestEnding) {
    guard !closing else { return }
    closing = true
    setUnreadCompletion(false)
    isBatchingDB = true
    cancelPermissionHooks()
    resumeApprovalPolicySwitchWaiters()

    let inTurnIds = cancelAndCloseTurnsForExit().union(releaseRecoveryWaits(in: sessionList))
    let removedInquiries = inquiryQueue.closeAll(ending: inquiryEnding)
    for session in sessionList { _ = session.partitionInboxForQuiesce() }
    transferCollectedGroupReports(groupTracker.drainAll())
    transferHeldReports(for: sessionList.filter { !$0.isRoot })
    recordExitUndeliveredAndCancelled(inTurnIds: inTurnIds)

    stoppingSessions.append(contentsOf: detachPendingUnconnectedChildren(matching: { _ in true }))
    for session in sessionList { session.markStopped() }
    for session in stoppingSessions { session.markStopped() }

    isBatchingDB = false
    flushDatabaseIfReady(isFinal: true)
    recorderAttached = false

    if removedInquiries { notify(.inquiriesChanged) }
    notify(.sessionsChanged)
  }

  func signalImmediateStop() {
    for session in sessionList + stoppingSessions {
      session.signalImmediateStop()
    }
  }

  @discardableResult
  func startShutdownTask() -> Task<Void, Never> {
    if let existing = shutdownTask { return existing }
    let targets = sessionList + stoppingSessions
    let grace = cancelGrace
    let task = Task { @MainActor [weak self] in
      await withTaskGroup(of: Void.self) { group in
        for session in targets {
          group.addTask { @MainActor in
            await session.stop(cancelGrace: grace)
          }
        }
      }
      self?.stoppingSessions.removeAll()
      self?.isShutdownComplete = true
    }
    shutdownTask = task
    return task
  }

  func shutdown() async {
    if let existing = shutdownTask {
      await existing.value
      return
    }
    prepareShutdown(inquiryEnding: .closed)
    let task = startShutdownTask()
    await task.value
  }

  func onTopSessionExited(_ reason: HarnessACPExitReason) {
    let message = HarnessTextSanitizer.sanitizeErrorMessage(
      reason.description, fallback: "ACP プロセスが終了しました。")
    triggerFatalShutdown(message: message)
  }

  func triggerFatalShutdown(message: String) {
    guard !closing else { return }
    emitSessionEndIfNeeded(reason: .fatalExit)
    prepareShutdown(inquiryEnding: .agentEnded)
    let task = startShutdownTask()
    onFatalShutdownStarted?(task)
    onFatal?(message)
    notify(.fatal(message))
  }

  func quiesceSubtree(root: HarnessSession) {
    let descendants = collectDescendants(of: root.id)
    let descendantIds = Set(descendants.map(\.id))
    let subtreeIds = descendantIds.union([root.id])

    cancelPermissionHooks { subtreeIds.contains($0) }
    let removedInquiries = inquiryQueue.close(forSessions: subtreeIds, ending: .agentEnded)
    var interruptedIds = cancelActiveTurns(in: descendants, cause: .interrupt)
    for session in [root] + descendants {
      session.cancelConnectionReplacement()
      session.cancelEffortQuery()
    }
    releaseRecoveryWait(root)
    root.pendingTurnContinuation = nil
    let deliveredWaitIds = releaseRecoveryWaits(in: descendants)
    for child in descendants { child.cancelReconnecting() }

    transferCollectedGroupReports(groupTracker.drain(forParents: subtreeIds))
    transferHeldReports(for: descendants)

    _ = root.scrubInboxForSubtreeQuiesce()
    for child in descendants where child.scrubInboxForSubtreeQuiesce() {
      interruptedIds.insert(child.id)
    }

    _ = root.closeWaits()
    interruptedIds.formUnion(
      closeWaitsAndRecordInterrupt(in: descendants, recordingAlso: deliveredWaitIds))

    for child in detachPendingUnconnectedChildren(matching: { descendantIds.contains($0.id) }) {
      stopDetachedSessionAsync(child)
    }
    let remaining = descendants.filter { sessionById[$0.id] != nil }
    enqueueInterruptNoticesAndReconcile(in: remaining, interruptedIds: interruptedIds)
    if removedInquiries { notify(.inquiriesChanged) }
  }

  private func cancelActiveTurns(
    in targets: [HarnessSession],
    cause: HarnessCancelCause
  ) -> Set<String> {
    var ids = Set<String>()
    for session in targets {
      guard let turn = session.turn, turn.cancelled == nil else { continue }
      turn.cancelled = cause
      session.cancelConnection()
      ids.insert(session.id)
    }
    return ids
  }

  private func cancelAndCloseTurnsForExit() -> Set<String> {
    var inTurnIds = Set<String>()
    for session in sessionList {
      if let turn = session.turn {
        inTurnIds.insert(session.id)
        turn.cancelled = .exit
        session.cancelConnection()
      }
      session.cancelConnectTask()
      if inTurnIds.contains(session.id) {
        _ = session.transcript.endTurn(closeRunningTools: true)
      } else {
        _ = session.transcript.closeRunning()
      }
    }
    return inTurnIds
  }

  private func partitionAllInboxes(
    recordingInterrupted interruptedIds: inout Set<String>
  ) -> [HarnessDelivery] {
    var recovered: [HarnessDelivery] = []
    for session in sessionList {
      let partitioned = session.partitionInboxForQuiesce()
      recovered.append(contentsOf: partitioned.recoveredHumans)
      if partitioned.removedControlMessages { interruptedIds.insert(session.id) }
    }
    return recovered
  }

  private func releaseRecoveryWaits(in targets: [HarnessSession]) -> Set<String> {
    var ids = Set<String>()
    for session in targets {
      let hadContinuation = session.pendingTurnContinuation != nil
      let released = releaseRecoveryWait(session)
      session.pendingTurnContinuation = nil
      if released?.inProgressTurn != nil || hadContinuation { ids.insert(session.id) }
    }
    return ids
  }

  private func closeWaitsAndRecordInterrupt(
    in targets: [HarnessSession], recordingAlso alsoRecorded: Set<String> = []
  ) -> Set<String> {
    var ids = Set<String>()
    for session in targets {
      let closedWaits = session.closeWaits()
      if !closedWaits.isEmpty || alsoRecorded.contains(session.id) {
        session.appendCommitted(.cancelled(cause: .interrupt, waits: closedWaits))
        ids.insert(session.id)
      }
    }
    return ids
  }

  private func recordExitUndeliveredAndCancelled(inTurnIds: Set<String>) {
    for session in sessionList {
      let pending = session.nonNoticeInboxDeliveries()
      if !pending.isEmpty {
        _ = session.transcript.add(.undelivered(items: pending))
      }
      let closedWaits = session.closeWaits()
      if !closedWaits.isEmpty || inTurnIds.contains(session.id) {
        _ = session.transcript.add(.cancelled(cause: .exit, waits: closedWaits))
      }
    }
  }

  private func enqueueInterruptNoticesAndReconcile(
    in targets: [HarnessSession],
    interruptedIds: Set<String>
  ) {
    for session in targets {
      if interruptedIds.contains(session.id) {
        session.enqueue(
          delivery: HarnessMessages.notice(
            cause: .interrupt,
            steeredInputs: session.transcript.committed.inputsSteeredIntoInterruptedTurn),
          answers: nil,
          startsTurn: false
        )
      }
      session.reconcile()
    }
  }

  func collectDescendants(of rootId: String) -> [HarnessSession] {
    var included: Set<String> = [rootId]
    var result: [HarnessSession] = []
    for session in sessionList where session.id != rootId {
      if let parentId = session.parentId, included.contains(parentId) {
        included.insert(session.id)
        result.append(session)
      }
    }
    return result
  }

  private func transferCollectedGroupReports(_ reports: [HarnessGroupTracker.CollectedReport]) {
    for report in reports {
      guard let parent = sessionById[report.parentId] else { continue }
      let answers: HarnessWait? = report.isChildPending ? nil : .child(report.childId)
      parent.enqueue(delivery: report.delivery, answers: answers, startsTurn: false)
    }
  }

  private func transferHeldReports(for children: [HarnessSession]) {
    for child in children {
      guard let parent = child.parent, let entryCount = child.heldReports.last?.entryCount,
        let body = child.takeHeldReportsOnly()
      else { continue }
      var delivery = HarnessMessages.childDone(
        childId: child.id,
        agent: child.agent,
        body: body,
        group: nil
      )
      delivery.childEntryCount = entryCount
      parent.enqueue(delivery: delivery, answers: nil, startsTurn: false)
    }
  }

  private func detachPendingUnconnectedChildren(
    matching predicate: (HarnessSession) -> Bool
  ) -> [HarnessSession] {
    var detached: [HarnessSession] = []
    var kept: [HarnessSession] = []
    for session in sessionList {
      if session.isPendingUnconnectedChild, predicate(session) {
        sessionById.removeValue(forKey: session.id)
        detached.append(session)
      } else {
        kept.append(session)
      }
    }
    sessionList = kept
    return detached
  }

  private func stopDetachedSessionAsync(_ child: HarnessSession) {
    child.markStopped()
    stoppingSessions.append(child)
    let grace = cancelGrace
    Task { @MainActor [weak self] in
      await child.stop(cancelGrace: grace)
      self?.stoppingSessions.removeAll { $0 === child }
    }
  }
}
