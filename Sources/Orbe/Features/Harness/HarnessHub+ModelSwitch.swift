import Foundation

struct HarnessModelSwitchCommand {
  let session: HarnessSession
  let connection: HarnessACPConnection
  let choice: HarnessModelChoice
  let model: String
  var effort: HarnessEffortChoice?
  let trigger: HarnessHandoffTrigger?

  func accepts(_ actual: String) -> Bool { trigger == nil || actual == model }
}

enum HarnessConfigChangeOutcome<Value> {
  case applied(Value)
  case superseded
  case topSessionExited
  case failed(Error)
}

extension HarnessHub {
  func setModel(_ value: String, origin: HarnessModelSwitchOrigin) async -> HarnessSetModelResult {
    guard !closing else { return .rejected("会話は終了しています。") }
    let root = rootSession
    guard root.configChange != .effort else {
      return rejectModel(requested: value, reason: "effort の変更を実行中のためモデルを切り替えられません。")
    }
    guard !isChangingRootModel else {
      return rejectModel(requested: value, reason: "モデル切替を実行中のため切り替えられません。")
    }
    guard !isApprovalPolicySwitching else {
      return rejectModel(requested: value, reason: "承認ポリシーの切替を実行中のためモデルを切り替えられません。")
    }
    guard root.process == .ready, let conn = root.connection else {
      return rejectModel(
        requested: value, reason: "親セッションが接続完了状態ではないためモデルを切り替えられません。")
    }
    guard let choice = root.currentModelChoice,
      choice.options.contains(where: { $0.value == value })
    else {
      let safeValue =
        HarnessTextSanitizer.sanitizeOptionalTitle(
          value, limit: HarnessTextSanitizer.defaultTitleLimit) ?? "（空）"
      return rejectModel(requested: value, reason: "モデル「\(safeValue)」は現在の選択肢に存在しません。")
    }
    let selection = HarnessModelTargetSelection(kind: root.kind, model: .explicit(value))
    guard !defersModelSelection, nextTurnModel == nil || !isRunning(selection) else {
      selectNextTurnModel(selection)
      return .appliesNextTurn
    }

    pauseRecoveryWaitForManualSwitch(root)
    let command = HarnessModelSwitchCommand(
      session: root, connection: conn, choice: choice, model: value, trigger: nil)
    let outcome = await switchModel(command) {
      nextTurnModel = nil
      settleRecoveryWaitAfterManualSwitch(root)
    }
    return finishManualModelSwitch(outcome, root: root, requested: value, origin: origin)
  }

  private func finishManualModelSwitch(
    _ outcome: HarnessConfigChangeOutcome<String>,
    root: HarnessSession,
    requested: String,
    origin: HarnessModelSwitchOrigin
  ) -> HarnessSetModelResult {
    switch outcome {
    case .applied(let actual):
      pendingAgyRetry = nil
      reevaluateRootExhaustedStopState()
      if origin == .manual {
        onManualModelSelection?(root.kind, actual)
        recordExplicitAgyRetry()
      }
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
      let result = rejectModel(requested: requested, reason: reason)
      resumePausedRecoveryWait(root)
      root.reconcile()
      return result
    }
  }

  func switchModel(
    _ command: HarnessModelSwitchCommand, recording: () -> Void = {}
  ) async -> HarnessConfigChangeOutcome<String> {
    let session = command.session
    let conn = command.connection
    let choiceBeforeSwitch = conn.modelChoice()
    let outcome = await changeConfig(.model, of: session, on: conn) {
      let actual = try await conn.setModel(command.model)
      return (
        model: actual,
        desiredEffort: try await session.applyEffortAfterModel(command.effort, on: conn)
      )
    }
    switch outcome {
    case .applied(let applied):
      let updated = command.choice.applying(applied.model, response: conn.modelChoice())
      withDatabaseBatch {
        session.applyModelSwitch(
          actual: applied.model, choice: updated, desiredEffort: applied.desiredEffort)
        guard command.accepts(applied.model) else {
          session.currentModelRevision &+= 1
          return
        }
        session.appendCommitted(
          .model(
            HarnessModelEntry(
              result: .switched, requested: command.model, current: applied.model,
              options: updated.options, error: nil, trigger: command.trigger)))
        recording()
      }
      recordModelChoice(updated, from: conn.probeSource, validity: conn.cacheValidity)
      recordReportedEffort(of: session)
      return .applied(applied.model)
    case .superseded: return .superseded
    case .topSessionExited: return .topSessionExited
    case .failed(let error):
      if !conn.hasExited, conn.modelChoice() != choiceBeforeSwitch {
        session.applyReportedConfig(conn.latestConfigOptions)
      }
      return .failed(error)
    }
  }

  func changeConfig<Value>(
    _ change: HarnessConfigChange,
    of session: HarnessSession,
    on conn: HarnessACPConnection,
    _ body: @MainActor () async throws -> Value
  ) async -> HarnessConfigChangeOutcome<Value> {
    let token = session.connectionToken
    session.configChange = change
    notify(.sessionsChanged)
    let result: Result<Value, Error>
    do {
      result = .success(try await body())
    } catch {
      result = .failure(error)
    }
    session.configChange = nil
    guard !closing, !session.stopped, session.connection === conn,
      session.connectionToken == token
    else { return .superseded }
    switch result {
    case .success(let value):
      return .applied(value)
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
