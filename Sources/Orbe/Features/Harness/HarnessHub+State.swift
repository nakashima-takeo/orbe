import Foundation

extension HarnessSessionState {
  /// 終了・タブ閉鎖・workspace 削除時に確認を求める稼働中・待ち中状態か（10 値網羅）。
  var requiresCloseConfirmation: Bool {
    switch self {
    case .connecting, .working, .permission, .waitingUser, .waitingParent, .waitingChild:
      true
    case .done, .cancelled, .failed, .idle:
      false
    }
  }
}

extension HarnessHub {
  /// 稼働中または待ち中のセッション／未回答の問い合わせがあるか。
  var hasActiveOrWaitingWork: Bool {
    guard !closing else { return false }
    if !inquiries.isEmpty { return true }
    return sessions.contains { $0.state.requiresCloseConfirmation }
  }

  /// 親・子・孫および停止処理中セッションのいずれかが指定種別のアダプタを使用中か。
  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    (sessionList + stoppingSessions).contains { $0.kind == kind && $0.isAdapterInUse }
  }

  var hasAnyAdapterInUse: Bool {
    (sessionList + stoppingSessions).contains(where: \.isAdapterInUse)
  }
}
