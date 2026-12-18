import Foundation

/// 親 `s1` の同一性を保ったまま、担当 CLI とモデルを別 CLI へ世代交代させる（make-before-break）。
/// 新親の接続・モデル適用・承認ポリシー適用がすべて通ってから旧親を計画切断し、失敗・中断時は旧親・履歴・DB を変えない。
extension HarnessHub {
  private struct HandoffAttempt {
    let oldConn: HarnessACPConnection
    let oldToken: UInt64
    let fromKind: HarnessAgentKind
    let fromModel: String?
    let context: HarnessHandoffContext?
    let prepared: HarnessSession.PreparedHandoff
  }

  private static let handoffCancelledMessage = "親 CLI の切り替えを中断しました。"

  /// ハブが保持する CLI 別既定モデルで別 CLI へ親を引き継ぐ。
  func handoffRoot(to targetKind: HarnessAgentKind) async -> HarnessParentHandoffResult {
    await handoffRoot(to: targetKind, model: .defaultModel(defaultModels[targetKind]))
  }

  func handoffRoot(
    to targetKind: HarnessAgentKind,
    model selection: HarnessHandoffModelSelection
  ) async -> HarnessParentHandoffResult {
    guard !Task.isCancelled else { return .rejected(Self.handoffCancelledMessage) }
    guard !closing else { return .rejected(HarnessParentHandoffBlocker.closing.message) }
    let root = rootSession
    guard targetKind != root.kind else {
      return .rejected("親セッションはすでに \(targetKind.rawValue) で接続しています。")
    }
    if let blocker = parentHandoffBlocker { return .rejected(blocker.message) }
    guard let oldConn = root.connection else {
      return .rejected(HarnessParentHandoffBlocker.notReady.message)
    }
    let initialModel: String?
    let initialModelMode: HarnessACPInitialModelMode
    switch selection {
    case .explicit(let raw):
      guard HarnessCatalogIdentifier.isValidModelName(raw) else {
        let safe =
          HarnessTextSanitizer.sanitizeOptionalTitle(
            raw, limit: HarnessTextSanitizer.defaultTitleLimit)
          ?? "（空）"
        return .rejected("モデル「\(safe)」は指定できない形式です。")
      }
      (initialModel, initialModelMode) = (raw, .required)
    case .defaultModel(let raw):
      let valid = raw.flatMap { HarnessCatalogIdentifier.isValidModelName($0) ? $0 : nil }
      (initialModel, initialModelMode) = (valid, .fallbackToCurrent)
    }

    let attempt: HandoffAttempt
    do {
      attempt = try contextProvider.withConnectionContext {
        try beginHandoff(
          oldConn: oldConn, targetKind: targetKind,
          initialModel: initialModel, initialModelMode: initialModelMode)
      }
    } catch {
      return .rejected(
        HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error), fallback: "親 CLI の起動準備に失敗しました。"))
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
  private func beginHandoff(
    oldConn: HarnessACPConnection,
    targetKind: HarnessAgentKind,
    initialModel: String?,
    initialModelMode: HarnessACPInitialModelMode
  ) throws -> HandoffAttempt {
    let root = rootSession
    let shouldInjectAndLog = isMaterialized || writtenCounts[root.id] != nil
    let context =
      shouldInjectAndLog
      ? HarnessHandoffContext.extract(
        .init(
          sessions: sessionList, cwd: cwd, contextProvider: contextProvider,
          fromKind: root.kind, fromModel: root.currentModel))
      : nil
    let prepared = try root.beginHandoffConnection(
      host: self,
      request: .init(
        targetKind: targetKind, initialModel: initialModel,
        initialModelMode: initialModelMode, handoffBlock: context?.promptBlock))
    return HandoffAttempt(
      oldConn: oldConn, oldToken: root.connectionToken, fromKind: root.kind,
      fromModel: root.currentModel, context: context, prepared: prepared)
  }

  private func finishHandoff(
    _ attempt: HandoffAttempt,
    outcome: Result<HarnessACPConnection, Error>
  ) async -> HarnessParentHandoffResult {
    let root = rootSession
    switch outcome {
    case .success(let newConn):
      if canCommitHandoff(attempt, newConn: newConn) {
        return commitHandoff(attempt, newConn: newConn)
      }
      await root.abandonHandoff(newConn, prepared: attempt.prepared)
      return settleRejectedHandoff(attempt, reason: Self.handoffCancelledMessage)
    case .failure(let error):
      await root.abandonHandoff(nil, prepared: attempt.prepared)
      let reason =
        error is CancellationError
        ? Self.handoffCancelledMessage
        : HarnessTextSanitizer.sanitizeErrorMessage(
          HarnessSession.describeError(error), fallback: "親 CLI の起動に失敗しました。")
      return settleRejectedHandoff(attempt, reason: reason)
    }
  }

  private func canCommitHandoff(_ attempt: HandoffAttempt, newConn: HarnessACPConnection) -> Bool {
    let root = rootSession
    guard let inFlight = root.inFlightHandoff, inFlight.prepared.token == attempt.prepared.token
    else {
      return false
    }
    return !Task.isCancelled && !closing && !root.stopped && !inFlight.cancelledByInterrupt
      && root.connection === attempt.oldConn && root.connectionToken == attempt.oldToken
      && !attempt.oldConn.hasExited && !newConn.hasExited
      && approvalPolicyRevision == attempt.prepared.approvalPolicyRevision
  }

  /// 主接続を同一ターン内で差し替え、実体化済みなら境界ログを、未実体化なら新親の初期接続記録を積んで 1 回で DB へ同期する。
  private func commitHandoff(
    _ attempt: HandoffAttempt,
    newConn: HarnessACPConnection
  ) -> HarnessParentHandoffResult {
    let root = rootSession
    let committed = withDatabaseBatch {
      let committed = root.commitHandoff(
        newConn, replacing: attempt.oldConn, prepared: attempt.prepared)
      guard let context = attempt.context else {
        root.replaceUnmaterializedHistory(with: committed)
        return committed
      }
      root.transcript.resetToolTrackingForHandoff()
      root.appendCommitted(
        .parentHandoff(
          HarnessParentHandoffEntry(
            fromKind: attempt.fromKind,
            fromModel: attempt.fromModel,
            toKind: root.kind,
            toModel: root.currentModel,
            recentTurnCount: context.recentTurnCount,
            changedFiles: context.changedFiles,
            totalChangedFileCount: context.totalChangedFileCount,
            resumableChildren: context.resumableChildren,
            totalResumableChildCount: context.totalResumableChildCount
          )))
      if let approvalFallback = committed.approvalFallback {
        root.appendCommitted(.approvalPolicy(approvalFallback))
      }
      if let modelFallback = committed.modelFallback {
        root.appendCommitted(.model(modelFallback))
      }
      return committed
    }
    recordModelChoice(committed.choice, for: root.kind)
    notify(.contextUsageChanged(sessionId: root.id, usage: nil))
    if newConn.info.supportsQuota {
      onUsageSignal?(.quotaCapableSessionConnected(kind: root.kind))
    }
    notify(.sessionsChanged)
    root.reconcile()
    return .switched(kind: root.kind, model: root.currentModel)
  }

  /// 終了・停止と競合したときは終了を理由に返し、旧親が計画外に終了していたときだけ致命終了へ合流し、
  /// それ以外は旧親のまま続行させる。
  private func settleRejectedHandoff(
    _ attempt: HandoffAttempt,
    reason: String
  ) -> HarnessParentHandoffResult {
    let root = rootSession
    if closing || root.stopped { return .rejected(HarnessParentHandoffBlocker.closing.message) }
    if root.connection === attempt.oldConn, attempt.oldConn.hasExited {
      let exit =
        attempt.oldConn.ioQueue.sync { attempt.oldConn.exitReason }
        ?? HarnessACPExitReason(cause: nil, exitCode: nil, signal: nil, stderrTail: "")
      if exit.cause != .requested {
        onTopSessionExited(exit)
        return .rejected(HarnessParentHandoffBlocker.closing.message)
      }
    }
    notify(.sessionsChanged)
    root.reconcile()
    return .rejected(reason)
  }
}
