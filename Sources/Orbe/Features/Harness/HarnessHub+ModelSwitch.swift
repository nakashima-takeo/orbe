import Foundation

struct HarnessModelSwitchCommand {
  let session: HarnessSession
  let connection: HarnessACPConnection
  let choice: HarnessModelChoice
  let model: String
  let trigger: HarnessHandoffTrigger?
}

enum HarnessModelSwitchOutcome {
  case switched(String)
  case superseded
  case topSessionExited
  case failed(Error)
}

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

    pauseRecoveryWaitForManualSwitch(root)
    let command = HarnessModelSwitchCommand(
      session: root, connection: conn, choice: choice, model: value, trigger: nil)
    let outcome = await switchModel(command) { settleRecoveryWaitAfterManualSwitch(root) }
    switch outcome {
    case .switched(let actual):
      if origin == .manual { onManualModelSelection?(root.kind, actual) }
      notify(.sessionsChanged)
      root.reconcile()
      return .switched(actual)
    case .superseded:
      resumePausedRecoveryWait(root)
      if !closing { notify(.sessionsChanged) }
      root.reconcile()
      return .rejected("会話は終了しています。")
    case .topSessionExited:
      return .rejected("会話は終了しています。")
    case .failed(let error):
      let reason = HarnessTextSanitizer.sanitizeErrorMessage(
        HarnessSession.describeError(error),
        fallback: "モデルの切り替えに失敗しました。"
      )
      let result = rejectModel(requested: value, reason: reason)
      resumePausedRecoveryWait(root)
      root.reconcile()
      return result
    }
  }

  func switchModel(
    _ command: HarnessModelSwitchCommand, recording: () -> Void = {}
  ) async -> HarnessModelSwitchOutcome {
    let session = command.session
    let conn = command.connection
    let token = session.connectionToken
    session.isModelSwitching = true
    notify(.sessionsChanged)
    let result: Result<String, Error>
    do {
      result = .success(try await conn.setModel(command.model))
    } catch {
      result = .failure(error)
    }
    session.isModelSwitching = false
    guard !closing, !session.stopped, session.connection === conn,
      session.connectionToken == token
    else { return .superseded }
    switch result {
    case .success(let actual):
      let updated = HarnessModelChoice(
        configId: command.choice.configId, currentValue: actual,
        options: conn.modelChoice()?.options ?? command.choice.options)
      withDatabaseBatch {
        session.applyModelSwitch(actual: actual, choice: updated)
        session.appendCommitted(
          .model(
            HarnessModelEntry(
              result: .switched, requested: command.model, current: actual,
              options: updated.options, error: nil, trigger: command.trigger)))
        recording()
      }
      recordModelChoice(updated, for: session.kind)
      return .switched(actual)
    case .failure(let error):
      if session.isRoot, case HarnessACPError.processExited(let reason) = error,
        reason.cause != .requested
      {
        onTopSessionExited(reason)
        return .topSessionExited
      }
      return .failed(error)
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
