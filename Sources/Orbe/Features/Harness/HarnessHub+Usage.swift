import Foundation

/// セッション別コンテキスト使用量の公開と、プラン使用量ストアへの通知・ライブ接続の貸し出し。
extension HarnessHub {
  func contextUsage(forSession id: String) -> HarnessContextUsage? {
    sessionById[id]?.contextUsage
  }

  func onSessionContextUsageChanged(_ session: HarnessSession) {
    guard !closing else { return }
    notify(.contextUsageChanged(sessionId: session.id, usage: session.contextUsage))
  }

  func onSessionUsageSignal(_ signal: HarnessUsageSignal) {
    guard !closing else { return }
    onUsageSignal?(signal)
  }

  /// ターン終了をプラン使用量ストアへ知らせる（完了は再取得の契機、実行時の上限到達は即時反映）。
  func emitTurnEndedUsageSignal(_ session: HarnessSession, result: HarnessTurnResult) {
    switch result {
    case .completed:
      onUsageSignal?(.turnCompleted(kind: session.kind, isRoot: session.isRoot))
    case .failed(let failure):
      // `agy` の裏取り済み超過は取り直した利用枠が既に反映済み。
      if case .quotaExceeded(let detail) = failure.kind, detail.source == .acpError {
        onUsageSignal?(
          .quotaExceeded(kind: session.kind, model: session.currentModel, detail: detail))
      }
    case .cancelled:
      break
    }
  }

  func verifyAgyQuotaExhaustion(forModel modelId: String?) async -> HarnessAgyExhaustionVerification
  {
    guard !closing, let verify = agyQuotaVerifier else { return .inconclusive }
    return await verify(modelId)
  }

  /// 親セッションの接続が `quota` 対応なら接続通知を出す。会話レジストリが `.active` への昇格を確定した直後に呼ぶ。
  func emitRootQuotaConnectedSignalIfSupported() {
    let root = rootSession
    guard !closing, root.process == .ready, let conn = root.connection, conn.info.supportsQuota
    else { return }
    onUsageSignal?(.quotaCapableSessionConnected(kind: root.kind))
  }

  /// 指定 CLI の稼働中で `quota` 対応の接続（親を優先）。
  func quotaCapableConnection(for kind: HarnessAgentKind) -> HarnessACPConnection? {
    guard !closing else { return nil }
    for session in sessionList where session.kind == kind && session.process == .ready {
      guard let conn = session.connection, conn.info.supportsQuota, !conn.hasExited else {
        continue
      }
      return conn
    }
    return nil
  }
}
