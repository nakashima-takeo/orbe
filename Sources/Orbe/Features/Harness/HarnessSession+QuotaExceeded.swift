import Foundation

/// ターン中の利用枠上限到達の判定（`claude` / `codex` の `-32003`、`agy` の警告文言と裏取り）。
extension HarnessSession {
  static func quotaExceededFailure(from error: Error) -> HarnessTurnFailure? {
    guard case HarnessACPError.rpcError(_, let code, _, let data) = error,
      code == HarnessACPError.quotaExceededCode
    else { return nil }
    let detail = HarnessACPDecode.quotaExceededData(from: data)
    return HarnessTurnFailure(
      message: describeError(error),
      kind: .quotaExceeded(
        HarnessTurnQuotaExceeded(
          poolId: detail.poolId, meterId: detail.meterId, resetsAt: detail.resetsAt,
          rateLimit: detail.rateLimit, source: .acpError)))
  }

  static func agyQuotaExceededFailure(
    _ verification: HarnessAgyExhaustionVerification
  ) -> HarnessTurnFailure? {
    guard case .exhausted(let poolId, let resetsAt) = verification else { return nil }
    return HarnessTurnFailure(
      message: HarnessMessages.agyQuotaExceededError,
      kind: .quotaExceeded(
        HarnessTurnQuotaExceeded(
          poolId: poolId, meterId: nil, resetsAt: resetsAt, rateLimit: nil,
          source: .agyWarningVerified)))
  }

  /// `agy` は上限到達を本文の警告と正常終了で返すため、警告を受けたターンだけ利用枠を取り直して裏を取る。
  /// 中断・停止・接続の切り替わりで待機を打ち切り、判定できなければ `nil`（通常の完了）とする。
  func verifyAgyQuotaWarningIfNeeded(
    stopReason: HarnessACPStopReason,
    turnState: HarnessTurnState,
    token: UInt64
  ) async -> HarnessAgyExhaustionVerification? {
    guard kind == .agy, stopReason == .endTurn, turnState.agyQuotaWarningDetected,
      turnState.cancelled == nil, turnState.forcedFailureReason == nil, let host
    else { return nil }
    let model = currentModel
    let task = Task { @MainActor [weak host] in
      await host?.verifyAgyQuotaExhaustion(forModel: model) ?? .inconclusive
    }
    agyVerifyTask = task
    defer { agyVerifyTask = nil }
    let verification = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    guard !host.isClosing, isActiveConnection(token: token), turnState.cancelled == nil,
      turnState.forcedFailureReason == nil
    else { return nil }
    return verification
  }

  /// 本文へ反映する前のチャンクで警告（改行直後の `⚠ `）を検知する。
  func trackAgyQuotaWarning(_ chunk: String) {
    guard kind == .agy, let turnState = turn, !turnState.agyQuotaWarningDetected else { return }
    let window = turnState.agyTrailingChars + chunk
    if window.range(of: "\n⚠ ") != nil {
      turnState.agyQuotaWarningDetected = true
    }
    turnState.agyTrailingChars = String(window.suffix(2))
  }

  /// 裏取りで上限到達が確定した警告を、進行中の応答本文から切り落とす（確定履歴・DB・ライブ表示へ残さない）。
  func trimAgyQuotaWarning() {
    emitEffect(transcript.trimActiveAgyQuotaWarning())
  }
}
