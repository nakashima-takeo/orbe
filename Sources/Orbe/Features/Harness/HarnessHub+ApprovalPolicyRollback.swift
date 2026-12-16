import Foundation

extension HarnessHub {
  struct ApprovalRollbackPlan {
    let rootNeedsRollback: Bool
    let targets: [ApprovalPolicyTarget]
  }

  func handleParentApprovalSwitchFailure(
    error: Error,
    context: ApprovalSwitchContext,
    results: [String: Result<HarnessACPModeApplyOutcome?, Error>],
    ownsCriticalSection: inout Bool
  ) async -> HarnessSetApprovalPolicyResult {
    if case HarnessACPError.processExited(let reason) = error, reason.cause != .requested {
      onTopSessionExited(reason)
      return .rejected("会話は終了しています。")
    }

    let plan = buildRollbackPlan(context: context, rootError: error, results: results)
    if !plan.targets.isEmpty {
      let rollbackResults = await applyApprovalModesInParallel(plan.targets)
      guard !closing, context.root.connection === context.rootConn,
        context.root.connectionToken == context.rootToken
      else { return .rejected("会話は終了しています。") }
      if let exitedResult = rejectIfRootExitedDuringSwitch(context.rootConn) {
        return exitedResult
      }

      if plan.rootNeedsRollback, case .failure(let rollbackError) = rollbackResults[context.root.id]
      {
        return handleUnrecoverableRootRollbackFailure(
          rollbackError: rollbackError, previousPolicy: context.previousPolicy)
      }

      let childRollbackTargets = plan.targets.filter { !$0.session.isRoot }
      if !childRollbackTargets.isEmpty {
        await isolateRollbackFailures(
          targets: childRollbackTargets,
          results: rollbackResults,
          previousPolicy: context.previousPolicy
        )
        guard !closing, context.root.connection === context.rootConn,
          context.root.connectionToken == context.rootToken
        else { return .rejected("会話は終了しています。") }
        if let exitedResult = rejectIfRootExitedDuringSwitch(context.rootConn) {
          return exitedResult
        }
      }
    }

    let reason = HarnessTextSanitizer.sanitizeErrorMessage(
      HarnessSession.describeError(error),
      fallback: "承認ポリシー「\(context.newPolicy.jaLabel)」へ切り替えられませんでした。"
    )
    return rejectOwnedApprovalSwitch(
      policy: context.newPolicy,
      requestedMode: context.root.kind.preferredACPModes(for: context.newPolicy).first,
      reason: reason,
      ownsCriticalSection: &ownsCriticalSection
    )
  }

  private func buildRollbackPlan(
    context: ApprovalSwitchContext,
    rootError: Error,
    results: [String: Result<HarnessACPModeApplyOutcome?, Error>]
  ) -> ApprovalRollbackPlan {
    let previousRootModes = context.root.kind.preferredACPModes(for: context.previousPolicy)
    let rootNeedsRollback =
      !Self.isDisconnectError(rootError)
      && !context.rootConn.hasExited
      && !context.rootConn.isCurrentApprovalMode(in: previousRootModes)

    var targets: [ApprovalPolicyTarget] = []
    if rootNeedsRollback {
      targets.append(
        ApprovalPolicyTarget(
          session: context.root, conn: context.rootConn, token: context.rootToken,
          preferred: previousRootModes))
    }
    for target in context.targets where !target.session.isRoot {
      guard target.session.process == .ready,
        target.session.connection === target.conn,
        target.session.connectionToken == target.token,
        !target.conn.hasExited,
        let outcome = results[target.session.id]
      else { continue }
      let previousModes = target.session.kind.preferredACPModes(for: context.previousPolicy)
      let needsRollback: Bool
      switch outcome {
      case .success:
        needsRollback = true
      case .failure(let childError):
        needsRollback =
          !Self.isDisconnectError(childError)
          && !target.conn.isCurrentApprovalMode(in: previousModes)
      }
      if needsRollback {
        targets.append(
          ApprovalPolicyTarget(
            session: target.session, conn: target.conn, token: target.token,
            preferred: previousModes))
      }
    }
    return ApprovalRollbackPlan(rootNeedsRollback: rootNeedsRollback, targets: targets)
  }

  private func handleUnrecoverableRootRollbackFailure(
    rollbackError: Error,
    previousPolicy: HarnessApprovalPolicy
  ) -> HarnessSetApprovalPolicyResult {
    if case HarnessACPError.processExited(let reason) = rollbackError, reason.cause != .requested {
      onTopSessionExited(reason)
      return .rejected("会話は終了しています。")
    }
    let detail = HarnessTextSanitizer.sanitizeErrorMessage(
      HarnessSession.describeError(rollbackError),
      fallback: "承認ポリシー「\(previousPolicy.jaLabel)」へ復帰できませんでした。"
    )
    let fatalReason =
      "承認ポリシー切替失敗後に親セッションを元の「\(previousPolicy.jaLabel)」へ復帰できなかったため、安全のため会話を停止しました（\(detail)）。"
    rootSession.appendCommitted(
      .approvalPolicy(
        HarnessApprovalPolicyEntry(
          result: .rejected,
          policy: previousPolicy,
          requestedMode: rootSession.kind.preferredACPModes(for: previousPolicy).first,
          appliedMode: nil,
          error: fatalReason
        )
      )
    )
    triggerFatalShutdown(message: fatalReason)
    return .rejected(fatalReason)
  }

  private func isolateRollbackFailures(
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
}
