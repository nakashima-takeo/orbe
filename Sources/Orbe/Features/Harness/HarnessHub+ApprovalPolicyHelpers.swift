import Foundation

extension HarnessHub {
  private struct SessionTokenKey: Hashable {
    let sessionId: String
    let token: UInt64
  }

  private struct ChildIsolationSnapshot {
    let session: HarnessSession
    let reason: String
    let token: UInt64
    let pump: Task<Void, Never>?
    let hadTurn: Bool
    let hadStarting: Bool
  }

  struct PendingChildIsolation {
    let session: HarnessSession
    let token: UInt64
    let pump: Task<Void, Never>?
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

  func isolateFailedChildren(_ failed: [(HarnessSession, String)]) async {
    let pending = prepareChildIsolationSync(failed)
    await finishChildIsolationAsync(pending)
  }

  /// 失敗子の同期封鎖フェーズ（`await` なし）。
  /// 最上位の失敗子へ `forcedFailureReason` を設定し `quiesceSubtree` を同期実行することで、
  /// 失敗子と配下子孫の問い合わせ閉鎖・稼働中ターン取消・接続解放準備を 1 ターンで完結させる。
  func prepareChildIsolationSync(
    _ failed: [(HarnessSession, String)]
  ) -> [PendingChildIsolation] {
    guard !closing, !failed.isEmpty else { return [] }
    let targets = failed.filter { !$0.0.isRoot }
    guard !targets.isEmpty else { return [] }

    let snapshots = targets.map { (session, reason) in
      ChildIsolationSnapshot(
        session: session,
        reason: reason,
        token: session.connectionToken,
        pump: session.turn != nil ? session.pumpTask : nil,
        hadTurn: session.turn != nil,
        hadStarting: session.hasStartingInbox || session.hasPendingTurnContinuation
      )
    }
    let quiescingFailedIds = Set(
      snapshots.compactMap { ($0.hadTurn || $0.hadStarting) ? $0.session.id : nil })
    sealActiveTurnSubtrees(in: snapshots, quiescingFailedIds: quiescingFailedIds)
    sealStartingInboxChildren(in: snapshots, quiescingFailedIds: quiescingFailedIds)
    // 隔離する子の自動引き継ぎが切替区間の終了を待っていれば起こす（強制失敗を見て抜け、隔離が待つポンプを終える）。
    resumeApprovalPolicySwitchWaiters()

    return snapshots.map {
      PendingChildIsolation(session: $0.session, token: $0.token, pump: $0.pump)
    }
  }

  private func sealActiveTurnSubtrees(
    in snapshots: [ChildIsolationSnapshot],
    quiescingFailedIds: Set<String>
  ) {
    var topActiveTurn: [HarnessSession] = []
    for item in snapshots where item.hadTurn {
      guard !Self.hasAncestor(of: item.session, in: quiescingFailedIds) else { continue }
      if let turn = item.session.turn, turn.forcedFailureReason == nil {
        turn.forcedFailureReason = item.reason
      }
      topActiveTurn.append(item.session)
    }
    guard !topActiveTurn.isEmpty else { return }
    withDatabaseBatch {
      for child in topActiveTurn {
        quiesceSubtree(root: child)
      }
    }
    for child in topActiveTurn {
      child.cancelConnection()
    }
  }

  private func sealStartingInboxChildren(
    in snapshots: [ChildIsolationSnapshot],
    quiescingFailedIds: Set<String>
  ) {
    for item in snapshots where !item.hadTurn && item.hadStarting {
      guard !Self.hasAncestor(of: item.session, in: quiescingFailedIds) else { continue }
      guard !item.session.hasForcedFailureInLineage else { continue }
      _ = item.session.scrubInboxForSubtreeQuiesce()
      onChildConnectFailed(item.session, reason: item.reason)
    }
  }

  func finishChildIsolationAsync(_ pending: [PendingChildIsolation]) async {
    guard !pending.isEmpty else { return }
    let grace = cancelGrace
    await withTaskGroup(of: Void.self) { group in
      for item in pending {
        group.addTask { @MainActor in
          await item.session.isolateConnection(
            expectedToken: item.token,
            expectedPump: item.pump,
            cancelGrace: grace
          )
        }
      }
    }
  }

  private static func hasAncestor(of session: HarnessSession, in ids: Set<String>) -> Bool {
    var cursor = session.parent
    while let current = cursor {
      if ids.contains(current.id) { return true }
      cursor = current.parent
    }
    return false
  }

  func resolvePendingPermissionsForNever() {
    cancelPermissionHooks()
    var drainedToResume: [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)] = []
    withDatabaseBatch {
      drainedToResume = drainPermissionsInBatch()
    }
    resumeDrainedPermissions(drainedToResume)
    if !drainedToResume.isEmpty {
      notify(.sessionsChanged)
    }
  }

  func drainPermissionsInBatch(
    excludingSessionIds: Set<String> = []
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
        session.process == .ready,
        let conn = session.connection,
        !conn.hasExited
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
    outcome: HarnessACPModeApplyOutcome?,
    appliesOnNextTurn: Bool = false
  ) -> HarnessApprovalPolicyEntry {
    switch outcome {
    case .applied(let requested, let actual):
      HarnessApprovalPolicyEntry(
        result: .switched, policy: policy, requestedMode: requested, appliedMode: actual,
        error: nil, appliesOnNextTurn: appliesOnNextTurn
      )
    case .fallback(let requested, let actual, let reason):
      HarnessApprovalPolicyEntry(
        result: .switched, policy: policy, requestedMode: requested, appliedMode: actual,
        error: HarnessSession.formatApprovalModeFallbackReason(
          policy: policy, requested: requested, actual: actual, reason: reason),
        appliesOnNextTurn: appliesOnNextTurn)
    case nil:
      HarnessApprovalPolicyEntry(
        result: .switched, policy: policy, requestedMode: nil, appliedMode: nil, error: nil,
        appliesOnNextTurn: appliesOnNextTurn)
    }
  }

  static func isDisconnectError(_ error: Error) -> Bool {
    if case HarnessACPError.processExited = error { return true }
    if case HarnessACPError.connectionClosed = error { return true }
    return false
  }
}
