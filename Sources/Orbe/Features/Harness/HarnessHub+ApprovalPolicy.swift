import Foundation

extension HarnessHub {
  struct ApprovalPolicyTarget {
    let session: HarnessSession
    let conn: HarnessACPConnection
    let token: UInt64
    let preferred: [String]
  }

  private struct ApprovalSwitchContext {
    let newPolicy: HarnessApprovalPolicy
    let previousPolicy: HarnessApprovalPolicy
    let root: HarnessSession
    let rootConn: HarnessACPConnection
    let rootToken: UInt64
    let targets: [ApprovalPolicyTarget]
  }

  struct FailedChildApprovalOutcome {
    let session: HarnessSession
    let reason: String
    let preferred: [String]
  }

  struct PreparedChildApprovalOutcomes {
    var succeeded: [(session: HarnessSession, outcome: HarnessACPModeApplyOutcome?)] = []
    var failed: [FailedChildApprovalOutcome] = []
  }

  static func selectAutoApproveOption(
    from options: [HarnessACPPermissionOption]
  ) -> HarnessACPPermissionOption? {
    options.first { $0.kind == .allowOnce } ?? options.first { $0.kind == .allowAlways }
  }

  func onChildApprovalPolicySyncFailed(_ session: HarnessSession, reason: String) {
    onChildConnectFailed(session, reason: reason)
  }

  func setApprovalPolicy(
    _ newPolicy: HarnessApprovalPolicy
  ) async -> HarnessSetApprovalPolicyResult {
    if let rejection = validateApprovalPolicySwitchPreconditions(for: newPolicy) {
      return rejection
    }
    let root = rootSession
    guard let rootConn = root.connection else {
      return rejectApprovalPolicy(
        policy: newPolicy,
        reason: "親セッションが接続完了状態ではないため承認ポリシーを切り替えられません。"
      )
    }
    if newPolicy == approvalPolicy {
      if newPolicy == .never { resolvePendingPermissionsForNever() }
      return .switched(newPolicy)
    }

    let rootToken = root.connectionToken
    if sessionList.contains(where: \.isPreTurnApprovalSyncing) {
      enterApprovalPolicyCriticalSection()
    }
    defer { finishApprovalPolicyCriticalSection() }
    if isApprovalPolicySwitching {
      await waitForPreTurnApprovalSyncsToSettle()
      guard !closing, root.process == .ready, root.connection === rootConn,
        root.connectionToken == rootToken
      else {
        return .rejected("会話は終了しています。")
      }
    }

    let targets = collectReadyApprovalTargets(root: root, rootConn: rootConn, policy: newPolicy)
    if let unsupported = preflightUnsupportedApprovalTarget(in: targets, policy: newPolicy) {
      return rejectApprovalPolicy(
        policy: newPolicy,
        requestedMode: root.kind.preferredACPModes(for: newPolicy).first,
        reason: unsupported
      )
    }

    if !isApprovalPolicySwitching {
      enterApprovalPolicyCriticalSection()
    }
    let context = ApprovalSwitchContext(
      newPolicy: newPolicy,
      previousPolicy: approvalPolicy,
      root: root,
      rootConn: rootConn,
      rootToken: rootToken,
      targets: targets
    )
    return await executeApprovalPolicySwitch(context)
  }

  private func executeApprovalPolicySwitch(
    _ context: ApprovalSwitchContext
  ) async -> HarnessSetApprovalPolicyResult {
    let results = await applyApprovalModesInParallel(context.targets)
    guard !closing, context.root.connection === context.rootConn,
      context.root.connectionToken == context.rootToken
    else {
      return .rejected("会話は終了しています。")
    }
    guard let rootResult = results[context.root.id] else {
      return rejectApprovalPolicy(
        policy: context.newPolicy,
        requestedMode: context.root.kind.preferredACPModes(for: context.newPolicy).first,
        reason: "親セッションへの承認ポリシー適用結果を取得できませんでした。"
      )
    }
    switch rootResult {
    case .failure(let error):
      return await handleParentApprovalSwitchFailure(
        error: error, context: context, results: results)
    case .success(let rootOutcome):
      return await commitParentApprovalSwitchSuccess(
        context: context, rootOutcome: rootOutcome, results: results)
    }
  }

  private func validateApprovalPolicySwitchPreconditions(
    for newPolicy: HarnessApprovalPolicy
  ) -> HarnessSetApprovalPolicyResult? {
    guard !closing else { return .rejected("会話は終了しています。") }
    guard !isApprovalPolicySwitching else {
      return rejectApprovalPolicy(
        policy: newPolicy,
        reason: "承認ポリシーの切替を実行中のため切り替えられません。"
      )
    }
    let root = rootSession
    guard !root.isModelSwitching else {
      return rejectApprovalPolicy(
        policy: newPolicy,
        reason: "モデル切替を実行中のため承認ポリシーを切り替えられません。"
      )
    }
    guard root.process == .ready, root.connection != nil else {
      return rejectApprovalPolicy(
        policy: newPolicy,
        reason: "親セッションが接続完了状態ではないため承認ポリシーを切り替えられません。"
      )
    }
    return nil
  }

  private func enterApprovalPolicyCriticalSection() {
    isApprovalPolicySwitching = true
    notify(.sessionsChanged)
  }

  private func waitForPreTurnApprovalSyncsToSettle() async {
    while !closing {
      guard let syncing = sessionList.first(where: \.isPreTurnApprovalSyncing) else { break }
      await syncing.waitForPreTurnApprovalSyncToFinish()
    }
  }

  private func finishApprovalPolicyCriticalSection() {
    guard isApprovalPolicySwitching else { return }
    isApprovalPolicySwitching = false
    guard !closing else { return }
    notify(.sessionsChanged)
    for session in sessionList {
      session.reconcile()
    }
  }

  private func collectReadyApprovalTargets(
    root: HarnessSession,
    rootConn: HarnessACPConnection,
    policy: HarnessApprovalPolicy
  ) -> [ApprovalPolicyTarget] {
    var targets: [ApprovalPolicyTarget] = [
      ApprovalPolicyTarget(
        session: root, conn: rootConn, token: root.connectionToken,
        preferred: root.kind.preferredACPModes(for: policy))
    ]
    for session in sessionList where !session.isRoot {
      guard session.process == .ready, let conn = session.connection, !conn.hasExited else {
        continue
      }
      targets.append(
        ApprovalPolicyTarget(
          session: session, conn: conn, token: session.connectionToken,
          preferred: session.kind.preferredACPModes(for: policy))
      )
    }
    return targets
  }

  private func preflightUnsupportedApprovalTarget(
    in targets: [ApprovalPolicyTarget],
    policy: HarnessApprovalPolicy
  ) -> String? {
    for target in targets where !target.conn.hasExited {
      if !target.conn.hasSupportedApprovalMode(in: target.preferred) {
        let scope = target.session.isRoot ? "親セッション" : "子セッション \(target.session.id)"
        return
          "\(scope)（\(target.session.kind.rawValue)）は承認ポリシー「\(policy.jaLabel)」に対応するモードを備えていません。"
      }
    }
    return nil
  }

  private func handleParentApprovalSwitchFailure(
    error: Error,
    context: ApprovalSwitchContext,
    results: [String: Result<HarnessACPModeApplyOutcome?, Error>]
  ) async -> HarnessSetApprovalPolicyResult {
    if case HarnessACPError.processExited(let reason) = error, reason.cause != .requested {
      isApprovalPolicySwitching = false
      onTopSessionExited(reason)
      return .rejected("会話は終了しています。")
    }

    let rollbackTargets = context.targets.compactMap { target -> ApprovalPolicyTarget? in
      guard !target.session.isRoot,
        case .success = results[target.session.id],
        target.session.process == .ready,
        target.session.connection === target.conn,
        target.session.connectionToken == target.token,
        !target.conn.hasExited
      else { return nil }
      return ApprovalPolicyTarget(
        session: target.session, conn: target.conn, token: target.token,
        preferred: target.session.kind.preferredACPModes(for: context.previousPolicy))
    }

    if !rollbackTargets.isEmpty {
      let rollbackResults = await applyApprovalModesInParallel(rollbackTargets)
      guard !closing, context.root.connection === context.rootConn,
        context.root.connectionToken == context.rootToken
      else { return .rejected("会話は終了しています。") }
      await isolateRollbackFailures(
        targets: rollbackTargets, results: rollbackResults, previousPolicy: context.previousPolicy)
      guard !closing, context.root.connection === context.rootConn,
        context.root.connectionToken == context.rootToken
      else { return .rejected("会話は終了しています。") }
    }

    let reason = HarnessTextSanitizer.sanitizeErrorMessage(
      HarnessSession.describeError(error),
      fallback: "承認ポリシー「\(context.newPolicy.jaLabel)」へ切り替えられませんでした。"
    )
    return rejectApprovalPolicy(
      policy: context.newPolicy,
      requestedMode: context.root.kind.preferredACPModes(for: context.newPolicy).first,
      reason: reason
    )
  }

  private func commitParentApprovalSwitchSuccess(
    context: ApprovalSwitchContext,
    rootOutcome: HarnessACPModeApplyOutcome?,
    results: [String: Result<HarnessACPModeApplyOutcome?, Error>]
  ) async -> HarnessSetApprovalPolicyResult {
    let childOutcomes = classifyChildApprovalResults(
      targets: context.targets, results: results, policy: context.newPolicy)
    let isolating = collectIsolatingSessionIds(for: childOutcomes.failed)

    var drainedToResume: [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)] = []
    withDatabaseBatch {
      approvalPolicy = context.newPolicy
      approvalPolicyRevision &+= 1
      let revision = approvalPolicyRevision
      context.root.appliedApprovalRevision = revision
      context.root.appendCommitted(
        .approvalPolicy(
          Self.makeRootSwitchedEntry(policy: context.newPolicy, outcome: rootOutcome)))
      recordChildApprovalOutcomes(childOutcomes, policy: context.newPolicy, revision: revision)
      if context.newPolicy == .never {
        drainedToResume = drainPermissionsInBatch(
          excludingSessionIds: isolating.quiescingSubtree,
          isolatingIds: isolating.allIsolating
        )
      }
    }

    let pendingIsolation = prepareChildIsolationSync(
      childOutcomes.failed.map { ($0.session, $0.reason) })
    resumeDrainedPermissions(drainedToResume)
    await finishChildIsolationAsync(pendingIsolation)
    guard !closing else { return .switched(context.newPolicy) }

    await convergeUnsyncedReadyChildren(
      for: context.newPolicy, targetRevision: approvalPolicyRevision)
    return .switched(context.newPolicy)
  }

  private func collectIsolatingSessionIds(
    for failed: [FailedChildApprovalOutcome]
  ) -> (quiescingSubtree: Set<String>, allIsolating: Set<String>) {
    var quiescingSubtree: Set<String> = []
    var allIsolating: Set<String> = []
    for item in failed {
      allIsolating.insert(item.session.id)
      if item.session.turn != nil || item.session.hasStartingInbox {
        quiescingSubtree.insert(item.session.id)
        for descendant in collectDescendants(of: item.session.id) {
          quiescingSubtree.insert(descendant.id)
          allIsolating.insert(descendant.id)
        }
      }
    }
    return (quiescingSubtree, allIsolating)
  }
}
