import Foundation

/// セッション内ハンドオフ 1 回の指定（親・子共通。手動の親ハンドオフと自動引き継ぎが同じ実行器を使う）。
struct SessionHandoffSpec {
  let session: HarnessSession
  let targetKind: HarnessAgentKind
  let initialModel: String?
  let initialModelMode: HarnessACPInitialModelMode
  let trigger: HarnessHandoffTrigger
  let reasonMeta: HarnessHandoffReasonMeta?
  /// 引き継ぎ文脈に使う確定履歴の件数上限（冒頭で上限到達した未完ターンを除き、元の指示の再投入と重複させない）。
  let contextEntryLimit: Int?
  /// 途中で上限到達した未完ターンを `[途中引き継ぎ]` として要約する。
  let inProgressTurnHint: Bool
  /// 回復待ちの再確認による引き継ぎなら、その待機の世代（待機が解かれていれば確定しない）。
  let recoveryGeneration: UInt64?
  /// 確定前の利用枠の裏取り（未接続の `claude` を回復待ちから再開するとき）。
  let verifyQuota: HarnessQuotaVerifier?
}

enum SessionHandoffOutcome: Equatable {
  case switched(kind: HarnessAgentKind, model: String?)
  /// 確定前の裏取りで、まだ使えないと分かった（何も変えずに破棄した）。
  case quotaStillExhausted
  case rejected(String)
}

/// セッションの同一性を保ったまま、担当 CLI とモデルを別 CLI へ世代交代させる（make-before-break）。
/// 新しい CLI の接続・モデル適用・承認ポリシー適用がすべて通ってから元の接続を計画切断し、失敗・中断時は
/// 元の接続・履歴・DB を変えない。休止中の子は元の接続を持たず、確定で稼働状態へ移る。
extension HarnessHub {
  private struct HandoffAttempt {
    let spec: SessionHandoffSpec
    let oldConn: HarnessACPConnection?
    let oldToken: UInt64
    let fromKind: HarnessAgentKind
    let fromModel: String?
    let context: HarnessHandoffContext?
    let prepared: HarnessSession.PreparedHandoff
  }

  private static func cliLabel(_ session: HarnessSession) -> String {
    session.isRoot ? "親 CLI" : "子セッション \(session.id) の CLI"
  }

  private static func handoffCancelledMessage(_ session: HarnessSession) -> String {
    "\(cliLabel(session)) の切り替えを中断しました。"
  }

  /// 親の手動ハンドオフ。親が回復待ちなら待機を一時停止して実行し、確定と同時に解き、失敗なら元へ戻す。
  func handoffRoot(
    to targetKind: HarnessAgentKind,
    model selection: HarnessHandoffModelSelection,
    origin: HarnessModelSwitchOrigin
  ) async -> HarnessParentHandoffResult {
    let root = rootSession
    guard !Task.isCancelled else { return .rejected(Self.handoffCancelledMessage(root)) }
    guard !closing else { return .rejected(HarnessParentHandoffBlocker.closing.message) }
    guard targetKind != root.kind else {
      return .rejected("親セッションはすでに \(targetKind.rawValue) で接続しています。")
    }
    if let blocker = parentHandoffBlocker { return .rejected(blocker.message) }
    guard root.connection != nil else {
      return .rejected(HarnessParentHandoffBlocker.notReady.message)
    }
    let initialModel: String?
    let initialModelMode: HarnessACPInitialModelMode
    switch selection {
    case .explicit(let raw):
      guard HarnessIdentifier.isValidModelName(raw) else {
        let safe =
          HarnessTextSanitizer.sanitizeOptionalTitle(
            raw, limit: HarnessTextSanitizer.defaultTitleLimit)
          ?? "（空）"
        return .rejected("モデル「\(safe)」は指定できない形式です。")
      }
      (initialModel, initialModelMode) = (raw, .required)
    case .cliDefault:
      (initialModel, initialModelMode) = (nil, .fallbackToCurrent)
    }

    pauseRecoveryWaitForManualSwitch(root)
    let outcome = await executeSessionHandoff(
      SessionHandoffSpec(
        session: root, targetKind: targetKind, initialModel: initialModel,
        initialModelMode: initialModelMode, trigger: .manual, reasonMeta: nil,
        contextEntryLimit: nil, inProgressTurnHint: false, recoveryGeneration: nil,
        verifyQuota: nil))
    switch outcome {
    case .switched(let kind, let model):
      if origin == .manual {
        switch selection {
        case .explicit: onManualModelSelection?(kind, model)
        case .cliDefault: onManualModelSelection?(kind, nil)
        }
      }
      return .switched(kind: kind, model: model)
    case .quotaStillExhausted:
      resumePausedRecoveryWait(root)
      return .rejected(Self.handoffCancelledMessage(root))
    case .rejected(let reason):
      resumePausedRecoveryWait(root)
      return .rejected(reason)
    }
  }

  func executeSessionHandoff(_ spec: SessionHandoffSpec) async -> SessionHandoffOutcome {
    let session = spec.session
    guard !closing, !session.stopped else {
      return .rejected(HarnessParentHandoffBlocker.closing.message)
    }
    let attempt: HandoffAttempt
    do {
      attempt = try contextProvider.withConnectionContext { try beginHandoff(spec) }
    } catch {
      return .rejected(
        HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error),
          fallback: "\(Self.cliLabel(session)) の起動準備に失敗しました。"))
    }
    setUnreadCompletion(false)
    notify(.sessionsChanged)

    let task = attempt.prepared.task
    let outcome: Result<HarnessACPConnection, Error>
    do {
      outcome = .success(
        try await withTaskCancellationHandler {
          try await task.value
        } onCancel: {
          task.cancel()
        })
    } catch {
      outcome = .failure(error)
    }
    return await finishHandoff(attempt, outcome: outcome)
  }

  /// 引き継ぎ文脈の抽出から新接続の起動・登録までを `await` を挟まず行う（`withConnectionContext` 内）。
  private func beginHandoff(_ spec: SessionHandoffSpec) throws -> HandoffAttempt {
    let session = spec.session
    let shouldInjectAndLog =
      !session.isRoot || isMaterialized || writtenCounts[session.id] != nil
    var source = handoffSource(
      for: session, fromKind: session.kind, fromModel: session.currentModel)
    source.targetEntryLimit = spec.contextEntryLimit
    source.inProgressTurnHint = spec.inProgressTurnHint
    let context = shouldInjectAndLog ? HarnessHandoffContext.extract(source) : nil
    let prepared = try session.beginHandoffConnection(
      host: self,
      request: .init(
        targetKind: spec.targetKind, initialModel: spec.initialModel,
        initialModelMode: spec.initialModelMode, handoffBlock: context?.promptBlock))
    return HandoffAttempt(
      spec: spec, oldConn: session.connection, oldToken: session.connectionToken,
      fromKind: session.kind, fromModel: session.currentModel, context: context,
      prepared: prepared)
  }

  private func handoffSource(
    for session: HarnessSession, fromKind: HarnessAgentKind, fromModel: String?
  ) -> HarnessHandoffContext.Source {
    HarnessHandoffContext.Source(
      target: session, subtreeSessions: [session] + collectDescendants(of: session.id),
      cwd: cwd, contextProvider: contextProvider, fromKind: fromKind, fromModel: fromModel)
  }

  /// 最後の引き継ぎで渡した文脈を、履歴から作り直す。引き継いだことが無ければ nil。
  func lastHandoffBlock(for session: HarnessSession) -> String? {
    let entries = session.transcript.committed
    for (index, entry) in entries.enumerated().reversed() {
      guard case .parentHandoff(let handoff) = entry else { continue }
      var source = handoffSource(
        for: session, fromKind: handoff.fromKind, fromModel: handoff.fromModel)
      source.targetEntryLimit = index
      return HarnessHandoffContext.extract(source).promptBlock
    }
    return nil
  }

  private func finishHandoff(
    _ attempt: HandoffAttempt,
    outcome: Result<HarnessACPConnection, Error>
  ) async -> SessionHandoffOutcome {
    let session = attempt.spec.session
    switch outcome {
    case .success(let newConn):
      guard canCommitHandoff(attempt, newConn: newConn) else {
        await session.abandonHandoff(newConn, prepared: attempt.prepared)
        return settleRejectedHandoff(attempt, reason: Self.handoffCancelledMessage(session))
      }
      if let verifyQuota = attempt.spec.verifyQuota {
        let verified = await verifyQuota(newConn)
        guard canCommitHandoff(attempt, newConn: newConn) else {
          await session.abandonHandoff(newConn, prepared: attempt.prepared)
          return settleRejectedHandoff(attempt, reason: Self.handoffCancelledMessage(session))
        }
        guard verified else {
          await session.abandonHandoff(newConn, prepared: attempt.prepared)
          notify(.sessionsChanged)
          return .quotaStillExhausted
        }
      }
      return commitHandoff(attempt, newConn: newConn)
    case .failure(let error):
      await session.abandonHandoff(nil, prepared: attempt.prepared)
      let reason =
        error is CancellationError
        ? Self.handoffCancelledMessage(session)
        : HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error), fallback: "\(Self.cliLabel(session)) の起動に失敗しました。")
      return settleRejectedHandoff(attempt, reason: reason)
    }
  }

  private func canCommitHandoff(_ attempt: HandoffAttempt, newConn: HarnessACPConnection) -> Bool {
    let session = attempt.spec.session
    guard let inFlight = session.inFlightHandoff,
      inFlight.prepared.token == attempt.prepared.token
    else {
      return false
    }
    return !Task.isCancelled && !closing && !session.stopped && !inFlight.cancelledByInterrupt
      && session.connection === attempt.oldConn && session.connectionToken == attempt.oldToken
      && attempt.oldConn?.hasExited != true && !newConn.hasExited
      && approvalPolicyRevision == attempt.prepared.approvalPolicyRevision
      && attempt.spec.recoveryGeneration.map { session.recoveryWait?.generation == $0 } ?? true
  }

  /// 主接続を同一ターン内で差し替え、実体化済み（子は常に）なら境界ログを、未実体化の親なら新しい CLI の初期接続記録を
  /// 積んで 1 回で DB へ同期する。手動の親ハンドオフなら同じ同期で親の回復待ちを解く。
  private func commitHandoff(
    _ attempt: HandoffAttempt,
    newConn: HarnessACPConnection
  ) -> SessionHandoffOutcome {
    let session = attempt.spec.session
    let committed = withDatabaseBatch {
      let committed = session.commitHandoff(
        newConn, replacing: attempt.oldConn, prepared: attempt.prepared)
      guard let context = attempt.context else {
        session.replaceUnmaterializedHistory(with: committed)
        settleRecoveryWaitAfterManualSwitch(session)
        return committed
      }
      session.transcript.resetToolTrackingForHandoff()
      var boundary = HarnessParentHandoffEntry(
        fromKind: attempt.fromKind,
        fromModel: attempt.fromModel,
        toKind: session.kind,
        toModel: session.currentModel,
        recentTurnCount: context.recentTurnCount,
        changedFiles: context.changedFiles,
        totalChangedFileCount: context.totalChangedFileCount,
        resumableChildren: context.resumableChildren,
        totalResumableChildCount: context.totalResumableChildCount
      ).withReason(trigger: attempt.spec.trigger, meta: attempt.spec.reasonMeta)
      boundary.excludedMCPServers = committed.connected.excludedMCPServers
      session.appendCommitted(.parentHandoff(boundary))
      if let approvalFallback = committed.approvalFallback {
        session.appendCommitted(.approvalPolicy(approvalFallback))
      }
      if let modelFallback = committed.modelFallback {
        session.appendCommitted(.model(modelFallback))
      }
      settleRecoveryWaitAfterManualSwitch(session)
      return committed
    }
    recordModelChoice(committed.choice, for: session.kind)
    notify(.contextUsageChanged(sessionId: session.id, usage: nil))
    if newConn.info.supportsQuota {
      onUsageSignal?(.quotaCapableSessionConnected(kind: session.kind))
    }
    notify(.sessionsChanged)
    session.reconcile()
    return .switched(kind: session.kind, model: session.currentModel)
  }

  /// 終了・停止と競合したときは終了を理由に返す。親の元の接続が計画外に終了していたときだけ致命終了へ合流し、
  /// 子は元の接続の解放をループへ任せる。それ以外は元の CLI のまま続行させる。
  private func settleRejectedHandoff(
    _ attempt: HandoffAttempt,
    reason: String
  ) -> SessionHandoffOutcome {
    let session = attempt.spec.session
    if closing || session.stopped {
      return .rejected(HarnessParentHandoffBlocker.closing.message)
    }
    if session.isRoot, let oldConn = attempt.oldConn, session.connection === oldConn,
      oldConn.hasExited
    {
      let exit =
        oldConn.ioQueue.sync { oldConn.exitReason }
        ?? HarnessACPExitReason(cause: nil, exitCode: nil, signal: nil, stderrTail: "")
      if exit.cause != .requested {
        onTopSessionExited(exit)
        return .rejected(HarnessParentHandoffBlocker.closing.message)
      }
    }
    notify(.sessionsChanged)
    session.reconcile()
    return .rejected(reason)
  }
}
