import Foundation

extension HarnessHub {
  private struct SessionTokenKey: Hashable {
    let sessionId: String
    let token: UInt64
  }

  func applyApprovalModesInParallel(
    _ targets: [ApprovalPolicyTarget]
  ) async -> [String: Result<HarnessACPModeApplyOutcome?, Error>] {
    await withTaskGroup(
      of: (String, Result<HarnessACPModeApplyOutcome?, Error>).self
    ) { group in
      for target in targets {
        let sessionId = target.session.id
        let conn = target.conn
        let preferred = target.preferred
        group.addTask {
          do {
            let outcome = try await conn.applyApprovalMode(preferredModes: preferred)
            return (sessionId, .success(outcome))
          } catch {
            return (sessionId, .failure(error))
          }
        }
      }
      var collected: [String: Result<HarnessACPModeApplyOutcome?, Error>] = [:]
      for await (sessionId, outcome) in group {
        collected[sessionId] = outcome
      }
      return collected
    }
  }

  func isolateRollbackFailures(
    targets: [ApprovalPolicyTarget],
    results: [String: Result<HarnessACPModeApplyOutcome?, Error>],
    previousPolicy: HarnessApprovalPolicy
  ) async {
    var failed: [(HarnessSession, String)] = []
    withDatabaseBatch {
      for target in targets {
        guard target.session.process == .ready,
          target.session.connection === target.conn,
          target.session.connectionToken == target.token,
          case .failure(let error) = results[target.session.id],
          !Self.isDisconnectError(error),
          !target.conn.hasExited
        else { continue }
        let reason = HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error),
          fallback: "承認ポリシー「\(previousPolicy.jaLabel)」への復帰に失敗しました。"
        )
        target.session.appendCommitted(
          .approvalPolicy(
            HarnessApprovalPolicyEntry(
              result: .rejected, policy: previousPolicy, requestedMode: target.preferred.first,
              appliedMode: nil, error: reason)))
        failed.append((target.session, reason))
      }
    }
    await isolateFailedChildren(failed)
  }

  func classifyChildApprovalResults(
    targets: [ApprovalPolicyTarget],
    results: [String: Result<HarnessACPModeApplyOutcome?, Error>],
    policy: HarnessApprovalPolicy
  ) -> PreparedChildApprovalOutcomes {
    var outcomes = PreparedChildApprovalOutcomes()
    for target in targets where !target.session.isRoot {
      guard target.session.process == .ready,
        target.session.connection === target.conn,
        target.session.connectionToken == target.token,
        let result = results[target.session.id]
      else { continue }
      switch result {
      case .success(let outcome):
        outcomes.succeeded.append((session: target.session, outcome: outcome))
      case .failure(let error):
        if Self.isDisconnectError(error) || target.conn.hasExited { continue }
        let reason = HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error),
          fallback: "承認ポリシー「\(policy.jaLabel)」を適用できませんでした。"
        )
        outcomes.failed.append(
          FailedChildApprovalOutcome(
            session: target.session, reason: reason, preferred: target.preferred))
      }
    }
    return outcomes
  }

  func recordChildApprovalOutcomes(
    _ outcomes: PreparedChildApprovalOutcomes,
    policy: HarnessApprovalPolicy,
    revision: UInt64
  ) {
    for item in outcomes.succeeded {
      item.session.appliedApprovalRevision = revision
      if let fallback = HarnessSession.makeApprovalFallbackEntry(item.outcome, policy: policy) {
        item.session.appendCommitted(.approvalPolicy(fallback))
      }
    }
    for failed in outcomes.failed {
      failed.session.appendCommitted(
        .approvalPolicy(
          HarnessApprovalPolicyEntry(
            result: .rejected, policy: policy, requestedMode: failed.preferred.first,
            appliedMode: nil, error: failed.reason)))
    }
  }

  func convergeUnsyncedReadyChildren(
    for policy: HarnessApprovalPolicy,
    targetRevision: UInt64
  ) async {
    var skippedDisconnected: Set<SessionTokenKey> = []
    while !closing {
      let unsynced = collectUnsyncedReadyChildren(
        policy: policy, targetRevision: targetRevision, skippedDisconnected: skippedDisconnected)
      guard !unsynced.isEmpty else { break }
      let batchResults = await applyApprovalModesInParallel(unsynced)
      guard !closing else { break }
      let childOutcomes = classifyChildApprovalResults(
        targets: unsynced, results: batchResults, policy: policy)
      for target in unsynced {
        if case .failure(let error) = batchResults[target.session.id],
          Self.isDisconnectError(error) || target.conn.hasExited
        {
          skippedDisconnected.insert(
            SessionTokenKey(sessionId: target.session.id, token: target.token))
        }
      }
      withDatabaseBatch {
        recordChildApprovalOutcomes(childOutcomes, policy: policy, revision: targetRevision)
      }
      await isolateFailedChildren(childOutcomes.failed.map { ($0.session, $0.reason) })
    }
  }

  private func collectUnsyncedReadyChildren(
    policy: HarnessApprovalPolicy,
    targetRevision: UInt64,
    skippedDisconnected: Set<SessionTokenKey>
  ) -> [ApprovalPolicyTarget] {
    sessionList.compactMap { session in
      guard !session.isRoot,
        session.process == .ready,
        session.appliedApprovalRevision != targetRevision,
        let conn = session.connection,
        !conn.hasExited
      else { return nil }
      let key = SessionTokenKey(sessionId: session.id, token: session.connectionToken)
      guard !skippedDisconnected.contains(key) else { return nil }
      return ApprovalPolicyTarget(
        session: session, conn: conn, token: session.connectionToken,
        preferred: session.kind.preferredACPModes(for: policy))
    }
  }

  enum PendingChildIsolation {
    case activeTurn(HarnessSession)
    case releaseOnly(HarnessSession)
  }

  func isolateFailedChildren(_ failed: [(HarnessSession, String)]) async {
    let pending = prepareChildIsolationSync(failed)
    await finishChildIsolationAsync(pending)
  }

  /// 失敗子の同期封鎖フェーズ（`await` なし）。
  /// `forcedFailureReason` 設定・問い合わせ一括閉鎖・`cancelConnection`・開始待ち失敗報告を
  /// 1 回のメインスレッドターン内で完結させ、隔離待機窓中の遅延許可やツール実行すり抜けを防ぐ。
  func prepareChildIsolationSync(
    _ failed: [(HarnessSession, String)]
  ) -> [PendingChildIsolation] {
    guard !closing, !failed.isEmpty else { return [] }
    let targets = failed.filter { !$0.0.isRoot }
    guard !targets.isEmpty else { return [] }

    for (child, reason) in targets {
      if let turn = child.turn, turn.forcedFailureReason == nil {
        turn.forcedFailureReason = reason
      }
    }

    var activeTurnInquiryIds: Set<String> = []
    var activeTurnChildren: [HarnessSession] = []
    for (child, _) in targets where child.turn != nil {
      activeTurnInquiryIds.insert(child.id)
      for descendant in collectDescendants(of: child.id) {
        activeTurnInquiryIds.insert(descendant.id)
      }
      activeTurnChildren.append(child)
    }
    if inquiryQueue.close(forSessions: activeTurnInquiryIds) {
      notify(.inquiriesChanged)
    }

    var pending: [PendingChildIsolation] = []
    for child in activeTurnChildren {
      child.cancelConnection()
      pending.append(.activeTurn(child))
    }

    for (child, reason) in targets where child.turn == nil {
      if child.hasStartingInbox, !child.hasForcedFailureInLineage {
        _ = child.scrubInboxForSubtreeQuiesce()
        onChildConnectFailed(child, reason: reason)
      }
      pending.append(.releaseOnly(child))
    }
    return pending
  }

  func finishChildIsolationAsync(_ pending: [PendingChildIsolation]) async {
    guard !pending.isEmpty else { return }
    await withTaskGroup(of: Void.self) { group in
      for item in pending {
        group.addTask { @MainActor [weak self] in
          guard let self else { return }
          switch item {
          case .activeTurn(let child):
            await self.finishActiveTurnChildIsolation(child)
          case .releaseOnly(let child):
            guard !self.closing else { return }
            await child.releaseConnection(exited: false)
          }
        }
      }
    }
  }

  private func finishActiveTurnChildIsolation(_ child: HarnessSession) async {
    if let pump = child.pumpTask {
      await HarnessSession.waitForTask(pump, grace: cancelGrace)
    }
    guard !closing else { return }
    if child.pumpTask != nil {
      let detached = await child.detachAndCloseConnection()
      if let pump = child.pumpTask {
        await pump.value
      }
      if detached {
        child.finalizeConnectionRelease(exited: false)
      }
      return
    }
    await child.releaseConnection(exited: false)
  }

  func resolvePendingPermissionsForNever() {
    var drainedToResume: [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)] = []
    withDatabaseBatch {
      drainedToResume = drainPermissionsInBatch(excludingSessionIds: [], isolatingIds: [])
    }
    resumeDrainedPermissions(drainedToResume)
    if !drainedToResume.isEmpty {
      notify(.sessionsChanged)
    }
  }

  func drainPermissionsInBatch(
    excludingSessionIds: Set<String> = [],
    isolatingIds: Set<String>
  ) -> [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)] {
    let drained = inquiryQueue.drainResolvablePermissions(
      excludingSessionIds: excludingSessionIds
    ) { options in
      Self.selectAutoApproveOption(from: options)?.optionId
    }
    var outcomes: [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)] = []
    for item in drained {
      if let session = sessionById[item.sessionId],
        session.acceptsTools,
        !isolatingIds.contains(item.sessionId)
      {
        session.appendCommitted(.autoApproved(title: item.historyTitle))
        outcomes.append((item, .selected(optionId: item.optionId)))
      } else {
        outcomes.append((item, .cancelled))
      }
    }
    return outcomes
  }

  func resumeDrainedPermissions(
    _ drained: [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)]
  ) {
    guard !drained.isEmpty else { return }
    for (item, outcome) in drained {
      item.continuation.resume(returning: outcome)
    }
    notify(.inquiriesChanged)
  }

  func rejectApprovalPolicy(
    policy: HarnessApprovalPolicy,
    requestedMode: String? = nil,
    reason: String
  ) -> HarnessSetApprovalPolicyResult {
    rootSession.appendCommitted(
      .approvalPolicy(
        HarnessApprovalPolicyEntry(
          result: .rejected, policy: policy, requestedMode: requestedMode,
          appliedMode: nil, error: reason)))
    notify(.sessionsChanged)
    return .rejected(reason)
  }

  static func makeRootSwitchedEntry(
    policy: HarnessApprovalPolicy,
    outcome: HarnessACPModeApplyOutcome?
  ) -> HarnessApprovalPolicyEntry {
    switch outcome {
    case .applied(let requested, let actual):
      HarnessApprovalPolicyEntry(
        result: .switched, policy: policy, requestedMode: requested, appliedMode: actual, error: nil
      )
    case .fallback(let requested, let actual, let reason):
      HarnessApprovalPolicyEntry(
        result: .switched, policy: policy, requestedMode: requested, appliedMode: actual,
        error: HarnessSession.formatApprovalModeFallbackReason(
          policy: policy, requested: requested, actual: actual, reason: reason))
    case nil:
      HarnessApprovalPolicyEntry(
        result: .switched, policy: policy, requestedMode: nil, appliedMode: nil, error: nil)
    }
  }

  static func isDisconnectError(_ error: Error) -> Bool {
    if case HarnessACPError.processExited = error { return true }
    if case HarnessACPError.connectionClosed = error { return true }
    return false
  }
}
