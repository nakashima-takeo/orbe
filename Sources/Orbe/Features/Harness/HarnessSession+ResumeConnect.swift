import Foundation

/// 確定前の利用枠の裏取り。新しい接続で実回復を確かめられたときだけ `true` を返す。
typealias HarnessQuotaVerifier = @MainActor (HarnessACPConnection) async -> Bool

/// 自動引き継ぎ・回復待ちの切替 1 回の結果。
enum HarnessAutoSwitchResult: Equatable {
  case switched
  /// 確定前の裏取りで、まだ上限到達のままと分かった（何も変えずに破棄した）。
  case quotaStillExhausted
  case failed(String)
  /// 中断・停止・会話の終了で打ち切った。
  case aborted
}

/// 休止中の子を同じ CLI で再開する 2 段階接続。確定するまで履歴・DB・受信箱を変えず、失敗・未回復なら
/// 新しい接続を回収して休止に戻す（自動引き継ぎのループが次の候補を試せるようにする）。
extension HarnessSession {
  func attemptResumeConnection(
    modelOverride: String?,
    verifyQuota: HarnessQuotaVerifier?
  ) async -> HarnessAutoSwitchResult {
    guard let host, !stopped, !host.isClosing, !isRoot, process == .none, agentSessionId != nil
    else { return .aborted }
    activeConnectCount += 1
    defer { activeConnectCount -= 1 }
    let task = beginConnectTask(host: host, resumed: true, modelOverride: modelOverride)
    let token = connectionToken
    let established: EstablishedConnection
    do {
      established = try await task.value
      if connectTask == task { connectTask = nil }
    } catch {
      if connectTask == task { connectTask = nil }
      guard connectionToken == token, !stopped, !host.isClosing else { return .aborted }
      process = .none
      host.onSessionStateChanged(self)
      return error is CancellationError ? .aborted : .failed(Self.describeError(error))
    }
    return await confirmResumeConnection(
      established.connection, prepared: established.prepared, token: token, host: host,
      verifyQuota: verifyQuota)
  }

  /// 接続できた後の確定。打ち切り・未回復なら新しい接続を回収し、それ以外は接続を採用する。
  private func confirmResumeConnection(
    _ conn: HarnessACPConnection,
    prepared: PreparedConnection,
    token: UInt64,
    host: HarnessSessionHost,
    verifyQuota: HarnessQuotaVerifier?
  ) async -> HarnessAutoSwitchResult {
    func isCurrent() -> Bool { !stopped && !host.isClosing && connectionToken == token }
    guard isCurrent() else {
      await abortEstablishedConnection(
        conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
      return .aborted
    }
    if let verifyQuota {
      let verified = await verifyQuota(conn)
      guard isCurrent() else {
        await abortEstablishedConnection(
          conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
        return .aborted
      }
      guard verified else {
        await abortEstablishedConnection(
          conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
        host.onSessionStateChanged(self)
        return .quotaStillExhausted
      }
    }
    completeConnection(conn, prepared: prepared, resumed: true, host: host)
    return .switched
  }
}
