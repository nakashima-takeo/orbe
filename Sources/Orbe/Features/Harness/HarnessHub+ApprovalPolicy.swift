import Foundation

extension HarnessHub {
  struct ApprovalPolicyTarget {
    let session: HarnessSession
    let conn: HarnessACPConnection
    let token: UInt64
    let preferred: [String]
  }

  struct ApprovalSwitchContext {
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

  func onRootApprovalPolicyDowngraded(to policy: HarnessApprovalPolicy) {
    approvalPolicy = policy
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
    var ownsCriticalSection = false
    defer {
      if ownsCriticalSection { finishApprovalPolicyCriticalSection() }
    }
    if sessionList.contains(where: \.isPreTurnApprovalSyncing) {
      enterApprovalPolicyCriticalSection(
        target: newPolicy, ownsCriticalSection: &ownsCriticalSection)
      await waitForPreTurnApprovalSyncsToSettle()
      guard !closing, root.process == .ready, root.connection === rootConn,
        root.connectionToken == rootToken
      else {
        return .rejected("会話は終了しています。")
      }
    }

    if let unsupported = preflightUnsupportedRootApproval(
      root: root, rootConn: rootConn, policy: newPolicy)
    {
      return rejectOwnedApprovalSwitch(
        policy: newPolicy,
        requestedMode: root.kind.preferredACPModes(for: newPolicy).first,
        reason: unsupported,
        ownsCriticalSection: &ownsCriticalSection
      )
    }

    if !ownsCriticalSection {
      enterApprovalPolicyCriticalSection(
        target: newPolicy, ownsCriticalSection: &ownsCriticalSection)
    }
    let targets = collectReadyApprovalTargets(root: root, rootConn: rootConn, policy: newPolicy)
    let context = ApprovalSwitchContext(
      newPolicy: newPolicy,
      previousPolicy: approvalPolicy,
      root: root,
      rootConn: rootConn,
      rootToken: rootToken,
      targets: targets
    )
    return await executeApprovalPolicySwitch(context, ownsCriticalSection: &ownsCriticalSection)
  }

  private func executeApprovalPolicySwitch(
    _ context: ApprovalSwitchContext,
    ownsCriticalSection: inout Bool
  ) async -> HarnessSetApprovalPolicyResult {
    var supportedTargets: [ApprovalPolicyTarget] = []
    var unsupportedChildren: [ApprovalPolicyTarget] = []
    for target in context.targets {
      if target.session.isRoot || target.conn.hasSupportedApprovalMode(in: target.preferred) {
        supportedTargets.append(target)
      } else {
        unsupportedChildren.append(target)
      }
    }
    var results = await applyApprovalModesInParallel(supportedTargets)
    let policyLabel = context.newPolicy.jaLabel
    for child in unsupportedChildren {
      let childId = child.session.id
      let kind = child.session.kind.rawValue
      let detail =
        "子セッション \(childId)（\(kind)）は承認ポリシー「\(policyLabel)」に対応するモードを備えていません。"
      results[childId] = .failure(
        HarnessACPError.approvalModeUnavailable(preferred: child.preferred, detail: detail))
    }

    guard !closing, context.root.connection === context.rootConn,
      context.root.connectionToken == context.rootToken
    else {
      return .rejected("会話は終了しています。")
    }
    if let exitedResult = rejectIfRootExitedDuringSwitch(context.rootConn) {
      return exitedResult
    }
    guard let rootResult = results[context.root.id] else {
      return rejectOwnedApprovalSwitch(
        policy: context.newPolicy,
        requestedMode: context.root.kind.preferredACPModes(for: context.newPolicy).first,
        reason: "親セッションへの承認ポリシー適用結果を取得できませんでした。",
        ownsCriticalSection: &ownsCriticalSection
      )
    }
    switch rootResult {
    case .failure(let error):
      return await handleParentApprovalSwitchFailure(
        error: error, context: context, results: results,
        ownsCriticalSection: &ownsCriticalSection)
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
    guard !sessionList.contains(where: { $0.configChange == .model || $0.isHandoffInProgress })
    else {
      return rejectApprovalPolicy(
        policy: newPolicy,
        reason: "モデル切替を実行中のため承認ポリシーを切り替えられません。"
      )
    }
    guard root.configChange != .effort else {
      return rejectApprovalPolicy(
        policy: newPolicy,
        reason: "effort の変更を実行中のため承認ポリシーを切り替えられません。"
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

  private func enterApprovalPolicyCriticalSection(
    target: HarnessApprovalPolicy,
    ownsCriticalSection: inout Bool
  ) {
    approvalPolicySwitchTarget = target
    ownsCriticalSection = true
    notify(.sessionsChanged)
  }

  private func waitForPreTurnApprovalSyncsToSettle() async {
    while !closing {
      guard let syncing = sessionList.first(where: \.isPreTurnApprovalSyncing) else { break }
      await syncing.waitForPreTurnApprovalSyncToFinish()
    }
  }

  private func finishApprovalPolicyCriticalSection() {
    guard approvalPolicySwitchTarget != nil else { return }
    approvalPolicySwitchTarget = nil
    guard !closing else { return }
    if approvalPolicy == .never {
      resolvePendingPermissionsForNever()
    }
    notify(.sessionsChanged)
    for session in sessionList {
      session.reconcile()
    }
  }

  func rejectOwnedApprovalSwitch(
    policy: HarnessApprovalPolicy,
    requestedMode: String? = nil,
    reason: String,
    ownsCriticalSection: inout Bool
  ) -> HarnessSetApprovalPolicyResult {
    let wasOwning = ownsCriticalSection
    if wasOwning {
      ownsCriticalSection = false
      approvalPolicySwitchTarget = nil
    }
    var drainedToResume: [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)] = []
    withDatabaseBatch {
      rootSession.appendCommitted(
        .approvalPolicy(
          HarnessApprovalPolicyEntry(
            result: .rejected, policy: policy, requestedMode: requestedMode,
            appliedMode: nil, error: reason)))
      if wasOwning, approvalPolicy == .never {
        drainedToResume = drainPermissionsInBatch()
      }
    }
    resumeDrainedPermissions(drainedToResume)
    notify(.sessionsChanged)
    if wasOwning, !closing {
      for session in sessionList {
        session.reconcile()
      }
    }
    return .rejected(reason)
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

  func rejectIfRootExitedDuringSwitch(
    _ conn: HarnessACPConnection
  ) -> HarnessSetApprovalPolicyResult? {
    guard conn.hasExited else { return nil }
    if let reason = conn.currentExitReason, reason.cause != .requested {
      onTopSessionExited(reason)
    }
    return .rejected("会話は終了しています。")
  }

  private func preflightUnsupportedRootApproval(
    root: HarnessSession,
    rootConn: HarnessACPConnection,
    policy: HarnessApprovalPolicy
  ) -> String? {
    let preferred = root.kind.preferredACPModes(for: policy)
    guard !rootConn.hasExited else { return nil }
    if !rootConn.hasSupportedApprovalMode(in: preferred) {
      return
        "親セッション（\(root.kind.rawValue)）は承認ポリシー「\(policy.jaLabel)」に対応するモードを備えていません。"
    }
    return nil
  }

  private func commitParentApprovalSwitchSuccess(
    context: ApprovalSwitchContext,
    rootOutcome: HarnessACPModeApplyOutcome?,
    results: [String: Result<HarnessACPModeApplyOutcome?, Error>]
  ) async -> HarnessSetApprovalPolicyResult {
    let childOutcomes = classifyChildApprovalResults(
      targets: context.targets, results: results, policy: context.newPolicy)
    let quiescingSubtree = collectQuiescingSubtreeIds(for: childOutcomes.failed)
    let appliesOnNextTurn =
      context.newPolicy != .never
      && hasSurvivingRunningNextTurnSession(
        excluding: quiescingSubtree, for: context.newPolicy)

    var drainedToResume: [(HarnessInquiryQueue.DrainedPermission, HarnessACPPermissionOutcome)] = []
    withDatabaseBatch {
      approvalPolicy = context.newPolicy
      approvalPolicyRevision &+= 1
      let revision = approvalPolicyRevision
      context.root.appliedApprovalRevision = revision
      context.root.appendCommitted(
        .approvalPolicy(
          Self.makeRootSwitchedEntry(
            policy: context.newPolicy,
            outcome: rootOutcome,
            appliesOnNextTurn: appliesOnNextTurn
          )))
      recordChildApprovalOutcomes(childOutcomes, policy: context.newPolicy, revision: revision)
      if context.newPolicy == .never {
        drainedToResume = drainPermissionsInBatch(excludingSessionIds: quiescingSubtree)
      }
    }
    if context.newPolicy == .never {
      cancelPermissionHooks { !quiescingSubtree.contains($0) }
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

  private func hasSurvivingRunningNextTurnSession(
    excluding excludedIds: Set<String>,
    for newPolicy: HarnessApprovalPolicy
  ) -> Bool {
    sessionList.contains { session in
      guard !excludedIds.contains(session.id),
        session.kind.approvalModeAppliesOnNextTurn,
        let turn = session.turn,
        turn.cancelled == nil,
        turn.forcedFailureReason == nil
      else { return false }
      guard let startedMode = turn.startedApprovalMode else { return true }
      return !session.kind.preferredACPModes(for: newPolicy).contains(startedMode)
    }
  }

  private func collectQuiescingSubtreeIds(
    for failed: [FailedChildApprovalOutcome]
  ) -> Set<String> {
    var quiescingSubtree: Set<String> = []
    for item in failed
    where item.session.turn != nil || item.session.hasStartingInbox
      || item.session.hasPendingTurnContinuation
    {
      quiescingSubtree.insert(item.session.id)
      for descendant in collectDescendants(of: item.session.id) {
        quiescingSubtree.insert(descendant.id)
      }
    }
    return quiescingSubtree
  }
}
