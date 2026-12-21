import Foundation

/// 自動引き継ぎで切り替える 1 候補と、境界ログ・モデル切替ログへ残す契機。
struct HarnessAutoSwitchTarget {
  let candidate: HarnessFallbackCandidate
  let trigger: HarnessHandoffTrigger
  let meta: HarnessHandoffReasonMeta
  /// 配信済みの未完ターン（引き継ぎ文脈の抽出範囲を決める。未配信なら `nil`）。
  let budget: ActiveTurnBudget?
  /// 回復待ちの再確認による切替なら、その待機の世代。
  let recoveryGeneration: UInt64?
  let verifyQuota: HarnessQuotaVerifier?
}

/// 自動引き継ぎの 1 候補への切替（稼働中の同一 CLI はモデル切替、休止中の同一 CLI は 2 段階の再開、別 CLI は
/// セッション内ハンドオフ）。手動選択の記録は残さない。
extension HarnessHub {
  typealias AutoSwitchTarget = HarnessAutoSwitchTarget

  func switchSession(
    _ session: HarnessSession, to target: AutoSwitchTarget
  ) async -> HarnessAutoSwitchResult {
    let candidate = target.candidate
    session.fallbackCycle.markTried(kind: candidate.kind, model: candidate.model)
    if candidate.kind != session.kind {
      let spec = SessionHandoffSpec(
        session: session,
        targetKind: candidate.kind,
        initialModel: candidate.model,
        initialModelMode: .required,
        trigger: target.trigger,
        reasonMeta: target.meta,
        contextEntryLimit: target.budget.flatMap {
          $0.hasProgress ? nil : $0.turnStartCommittedCount
        },
        inProgressTurnHint: target.budget?.hasProgress == true,
        recoveryGeneration: target.recoveryGeneration,
        verifyQuota: target.verifyQuota)
      switch await executeSessionHandoff(spec) {
      case .switched: return .switched
      case .quotaStillExhausted: return .quotaStillExhausted
      case .rejected(let reason): return .failed(reason)
      }
    }
    if session.process == .ready, session.connection != nil {
      return await executeAutoModelSwitch(
        session, model: candidate.model, trigger: target.trigger)
    }
    let modelOverride = candidate.model == session.currentModel ? nil : candidate.model
    let result = await session.attemptResumeConnection(
      modelOverride: modelOverride, verifyQuota: target.verifyQuota)
    if result == .switched, let modelOverride, !closing {
      session.appendCommitted(
        .model(
          HarnessModelEntry(
            result: .switched, requested: modelOverride, current: session.currentModel,
            options: session.currentModelChoice?.options ?? [], error: nil,
            trigger: target.trigger)))
      notify(.sessionsChanged)
    }
    return result
  }

  /// 稼働中の同一 CLI のモデルを切り替える（親・子共通）。
  func executeAutoModelSwitch(
    _ session: HarnessSession, model: String, trigger: HarnessHandoffTrigger
  ) async -> HarnessAutoSwitchResult {
    guard let conn = session.connection, session.process == .ready else {
      return .failed(HarnessMessages.autoFallbackSwitchFailedReason)
    }
    guard let choice = session.currentModelChoice,
      choice.options.contains(where: { $0.value == model })
    else {
      return .failed(HarnessMessages.autoFallbackModelNotInOptions(model))
    }
    let token = session.connectionToken
    session.isModelSwitching = true
    notify(.sessionsChanged)
    let outcome: Result<String, Error>
    do {
      outcome = .success(try await conn.setModel(model))
    } catch {
      outcome = .failure(error)
    }
    session.isModelSwitching = false
    guard !closing, !session.stopped, session.connection === conn,
      session.connectionToken == token
    else { return .aborted }
    switch outcome {
    case .success(let actual):
      let updated = HarnessModelChoice(
        configId: choice.configId, currentValue: actual,
        options: conn.modelChoice()?.options ?? choice.options)
      withDatabaseBatch {
        session.applyModelSwitch(actual: actual, choice: updated)
        session.appendCommitted(
          .model(
            HarnessModelEntry(
              result: .switched, requested: model, current: actual, options: updated.options,
              error: nil, trigger: trigger)))
      }
      recordModelChoice(updated, for: session.kind)
      notify(.sessionsChanged)
      return .switched
    case .failure(let error):
      if session.isRoot, case HarnessACPError.processExited(let reason) = error,
        reason.cause != .requested
      {
        onTopSessionExited(reason)
        return .aborted
      }
      return .failed(HarnessSession.describeError(error))
    }
  }

  /// 確定前に新しい接続で利用枠を取り直し、最新の判定材料で候補がまだ選べるかを確かめる裏取り。
  /// `requiresPlan` は定額枠で選んだ候補（従量課金枠だけで使える状態へ落ちたら選べないとみなす）。
  func makeQuotaVerifier(
    _ candidate: HarnessFallbackCandidate, requiresPlan: Bool
  ) -> HarnessQuotaVerifier {
    { [weak self] conn in
      guard let self, !self.closing else { return false }
      guard conn.info.supportsQuota else { return true }
      switch await Self.fetchQuotaStatus(
        conn, timeout: self.recoveryServices.timing.claudeQuotaVerifyTimeout)
      {
      case .unsupported:
        return true
      case .failed:
        return false
      case .fetched(let status):
        guard !self.closing else { return false }
        self.onUsageSignal?(.quotaStatusUpdated(kind: candidate.kind, status: status))
        guard let launch = self.fallbackLaunchContextProvider?() else { return true }
        let evaluation = HarnessFallbackEvaluator.evaluate(
          kind: candidate.kind, model: candidate.model, policy: launch.policy)
        return evaluation.isUsable || (!requiresPlan && evaluation.canFallbackToOverage)
      }
    }
  }

  enum QuotaFetchOutcome: Sendable {
    case fetched(HarnessACPQuotaStatus)
    /// `quota/status` を持たない（裏取りできないので確認済みとみなす）。
    case unsupported
    /// 時間切れ・通信エラー。
    case failed
  }

  nonisolated static func fetchQuotaStatus(
    _ conn: HarnessACPConnection, timeout: TimeInterval
  ) async -> QuotaFetchOutcome {
    await withTaskGroup(of: QuotaFetchOutcome.self) { group in
      group.addTask {
        do {
          return .fetched(try await conn.fetchQuotaStatus())
        } catch HarnessACPError.rpcError(_, let code, _, _) where code == -32601 {
          return .unsupported
        } catch {
          return .failed
        }
      }
      group.addTask {
        try? await Task.sleep(for: .seconds(timeout))
        return .failed
      }
      let first = await group.next() ?? .failed
      group.cancelAll()
      return first
    }
  }

  func waitForApprovalPolicySwitchToFinish() async {
    guard isApprovalPolicySwitching else { return }
    await withCheckedContinuation { continuation in
      approvalPolicySwitchWaiters.append(continuation)
    }
  }

  func resumeApprovalPolicySwitchWaiters() {
    resumeStricteningPermissionWaiters()
    guard !approvalPolicySwitchWaiters.isEmpty else { return }
    let waiters = approvalPolicySwitchWaiters
    approvalPolicySwitchWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }
}
