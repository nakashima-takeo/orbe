import Foundation

/// 親の同一 CLI 内の手動モデル切替。
extension HarnessHub {
  func setModel(_ value: String, origin: HarnessModelSwitchOrigin) async -> HarnessSetModelResult {
    guard !closing else { return .rejected("会話は終了しています。") }
    let root = rootSession
    guard !root.isModelSwitching, !root.isHandoffInProgress, root.recoveryWait?.isProbing != true
    else {
      return rejectModel(requested: value, reason: "モデル切替を実行中のため切り替えられません。")
    }
    guard !isApprovalPolicySwitching else {
      return rejectModel(requested: value, reason: "承認ポリシーの切替を実行中のためモデルを切り替えられません。")
    }
    guard root.process == .ready, let conn = root.connection else {
      return rejectModel(
        requested: value, reason: "親セッションが接続完了状態ではないためモデルを切り替えられません。")
    }
    guard root.turn == nil, !root.hasPendingTurnContinuation,
      !root.hasStartingInbox || root.recoveryWait != nil
    else {
      return rejectModel(
        requested: value, reason: "親セッションのターン進行中または開始待ち中はモデルを切り替えられません。")
    }
    guard let choice = root.currentModelChoice,
      choice.options.contains(where: { $0.value == value })
    else {
      let safeValue =
        HarnessTextSanitizer.sanitizeOptionalTitle(
          value, limit: HarnessTextSanitizer.defaultTitleLimit) ?? "（空）"
      return rejectModel(requested: value, reason: "モデル「\(safeValue)」は現在の選択肢に存在しません。")
    }

    let context = ModelSwitchContext(
      conn: conn, token: root.connectionToken, requested: value, choice: choice, origin: origin)
    pauseRecoveryWaitForManualSwitch(root)
    root.isModelSwitching = true
    notify(.sessionsChanged)
    do {
      let actual = try await conn.setModel(value)
      return finishModelSwitch(context: context, outcome: .success(actual))
    } catch {
      return finishModelSwitch(context: context, outcome: .failure(error))
    }
  }

  private struct ModelSwitchContext {
    let conn: HarnessACPConnection
    let token: UInt64
    let requested: String
    let choice: HarnessModelChoice
    let origin: HarnessModelSwitchOrigin
  }

  private func finishModelSwitch(
    context: ModelSwitchContext,
    outcome: Result<String, Error>
  ) -> HarnessSetModelResult {
    let root = rootSession
    root.isModelSwitching = false
    guard !closing, root.connection === context.conn, root.connectionToken == context.token else {
      resumePausedRecoveryWait(root)
      if !closing { notify(.sessionsChanged) }
      root.reconcile()
      return .rejected("会話は終了しています。")
    }
    switch outcome {
    case .success(let actual):
      let updatedChoice = HarnessModelChoice(
        configId: context.choice.configId,
        currentValue: actual,
        options: context.conn.modelChoice()?.options ?? context.choice.options
      )
      withDatabaseBatch {
        root.applyModelSwitch(actual: actual, choice: updatedChoice)
        root.appendCommitted(
          .model(
            HarnessModelEntry(
              result: .switched, requested: context.requested, current: actual,
              options: updatedChoice.options, error: nil
            )))
        settleRecoveryWaitAfterManualSwitch(root)
      }
      recordModelChoice(updatedChoice, for: root.kind)
      if context.origin == .manual { onManualModelSelection?(root.kind, actual) }
      notify(.sessionsChanged)
      root.reconcile()
      return .switched(actual)
    case .failure(let error):
      if case HarnessACPError.processExited(let reason) = error, reason.cause != .requested {
        onTopSessionExited(reason)
        return .rejected("会話は終了しています。")
      }
      let reason = HarnessTextSanitizer.sanitizeErrorMessage(
        HarnessSession.describeError(error),
        fallback: "モデルの切り替えに失敗しました。"
      )
      let result = rejectModel(requested: context.requested, reason: reason)
      resumePausedRecoveryWait(root)
      root.reconcile()
      return result
    }
  }

  private func rejectModel(requested: String, reason: String) -> HarnessSetModelResult {
    recordModelRejection(requested: requested, reason: reason)
    return .rejected(reason)
  }

  private func recordModelRejection(requested: String, reason: String) {
    let root = rootSession
    let choice = root.currentModelChoice
    root.appendCommitted(
      .model(
        HarnessModelEntry(
          result: .rejected,
          requested: requested,
          current: root.currentModel ?? choice?.currentValue,
          options: choice?.options ?? [],
          error: reason
        )
      )
    )
    notify(.sessionsChanged)
  }
}
