import Foundation

extension HarnessHub {
  func onSessionTurnEnded(_ session: HarnessSession, result: HarnessTurnResult) {
    guard !closing else { return }
    withDatabaseBatch {
      var shouldMarkUnread = false
      switch result {
      case .completed(let meta):
        shouldMarkUnread = handleTurnCompleted(session, meta: meta)
      case .cancelled(let cause):
        session.appendCommitted(.outcome(.cancelled(cause: cause)))
      case .failed(let reason):
        shouldMarkUnread = handleTurnFailed(session, reason: reason)
      }
      if detectParentWaitDeadlockIfNeeded() {
        shouldMarkUnread = true
      }
      if shouldMarkUnread {
        setUnreadCompletion(true)
      }
    }
    if case .completed = result {
      onUsageSignal?(.turnCompleted(kind: session.kind, isRoot: session.isRoot))
    }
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
    guard !waiting.isEmpty else { return false }
    rootSession.appendCommitted(.deadlock(waitingChildren: waiting))
    return true
  }

  /// 全セッションの進行中ターン・待機・問い合わせを一括中断し、未配信の `human`/`skill` 入力を返す。
  @discardableResult
  func interrupt() -> [HarnessDelivery] {
    guard !closing else { return [] }
    setUnreadCompletion(false)
    var interruptedIds = Set<String>()
    var recoveredHumans: [HarnessDelivery] = []
    var removedInquiries = false

    rootSession.cancelInFlightHandoff()
    withDatabaseBatch {
      interruptedIds.formUnion(cancelActiveTurns(in: sessionList, cause: .interrupt))
      for session in sessionList { session.cancelReconnecting() }
      removedInquiries = inquiryQueue.closeAll()
      recoveredHumans = partitionAllInboxes(recordingInterrupted: &interruptedIds)
      transferCollectedGroupReports(groupTracker.drainAll())
      transferHeldReports(for: sessionList.filter { !$0.isRoot })
      interruptedIds.formUnion(closeWaitsAndRecordInterrupt(in: sessionList))
      for child in detachPendingUnconnectedChildren(matching: { _ in true }) {
        stopDetachedSessionAsync(child)
      }
      enqueueInterruptNoticesAndReconcile(in: sessionList, interruptedIds: interruptedIds)
    }

    if removedInquiries { notify(.inquiriesChanged) }
    notify(.sessionsChanged)
    return recoveredHumans
  }

  /// 終了時の同期整理を行い、1 トランザクションで DB を確定した直後にレコーダーをデタッチする（冪等）。
  func prepareShutdown() {
    guard !closing else { return }
    closing = true
    setUnreadCompletion(false)
    isBatchingDB = true

    let inTurnIds = cancelAndCloseTurnsForExit()
    let removedInquiries = inquiryQueue.closeAll()
    for session in sessionList { _ = session.partitionInboxForQuiesce() }
    transferCollectedGroupReports(groupTracker.drainAll())
    transferHeldReports(for: sessionList.filter { !$0.isRoot })
    recordExitUndeliveredAndCancelled(inTurnIds: inTurnIds)

    stoppingSessions.append(contentsOf: detachPendingUnconnectedChildren(matching: { _ in true }))
    for session in sessionList { session.markStopped() }
    for session in stoppingSessions { session.markStopped() }

    isBatchingDB = false
    flushDatabaseIfReady()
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
    prepareShutdown()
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
    prepareShutdown()
    let task = startShutdownTask()
    onFatalShutdownStarted?(task)
    onFatal?(message)
    notify(.fatal(message))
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
      role: session.role ?? "",
      body: body,
      group: groupTracker.groupName(forChild: session.id)
    )
    deliverChildReport(child: session, parent: parent, delivery: delivery)
    return false
  }

  private func handleTurnFailed(_ session: HarnessSession, reason: String) -> Bool {
    guard let parent = session.parent else {
      closeOpenGroups(for: session)
      session.appendCommitted(.outcome(.failed(reason: reason, waits: session.waits)))
      return session.waits.isEmpty && !session.hasStartingInbox
    }
    quiesceSubtree(root: session)
    reportChildFailure(
      session,
      parent: parent,
      reason: reason,
      lastMessage: session.takeJoinedReportBody()
    )
    return false
  }

  private func reportChildFailure(
    _ session: HarnessSession,
    parent: HarnessSession,
    reason: String,
    lastMessage: String?
  ) {
    session.appendCommitted(.outcome(.failed(reason: reason, waits: [])))
    let normalized = lastMessage.flatMap { $0.isEmpty ? nil : $0 }
    let delivery = HarnessMessages.childFailed(
      childId: session.id,
      role: session.role ?? "",
      reason: reason,
      lastMessage: normalized,
      group: groupTracker.groupName(forChild: session.id)
    )
    deliverChildReport(child: session, parent: parent, delivery: delivery)
  }

  /// 子失敗時の単一報告不変条件を守るため、配下サブツリーを局所停止する。
  /// `root` 自身の `heldReports` は直後の `childFailed` へ連結するため移送しない。
  func quiesceSubtree(root: HarnessSession) {
    let descendants = collectDescendants(of: root.id)
    let descendantIds = Set(descendants.map(\.id))
    let subtreeIds = descendantIds.union([root.id])

    let removedInquiries = inquiryQueue.close(forSessions: subtreeIds)
    var interruptedIds = cancelActiveTurns(in: descendants, cause: .interrupt)
    for child in descendants { child.cancelReconnecting() }

    transferCollectedGroupReports(groupTracker.drain(forParents: subtreeIds))
    transferHeldReports(for: descendants)

    _ = root.scrubInboxForSubtreeQuiesce()
    for child in descendants where child.scrubInboxForSubtreeQuiesce() {
      interruptedIds.insert(child.id)
    }

    _ = root.closeWaits()
    interruptedIds.formUnion(closeWaitsAndRecordInterrupt(in: descendants))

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

  private func closeWaitsAndRecordInterrupt(in targets: [HarnessSession]) -> Set<String> {
    var ids = Set<String>()
    for session in targets {
      let closedWaits = session.closeWaits()
      if !closedWaits.isEmpty {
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
          delivery: HarnessMessages.notice(cause: .interrupt),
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
      guard let parent = child.parent, let body = child.takeHeldReportsOnly() else { continue }
      let delivery = HarnessMessages.childDone(
        childId: child.id,
        role: child.role ?? "",
        body: body,
        group: nil
      )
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
