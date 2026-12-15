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
  var isModelSwitching: Bool { !closing && rootSession.isModelSwitching }

  var modelSwitchBlocker: HarnessModelSwitchBlocker? {
    if closing { return .closing }
    let root = rootSession
    if root.isModelSwitching { return .switching }
    if isApprovalPolicySwitching { return .approvalPolicySwitching }
    if root.process != .ready || root.connection == nil { return .notReady }
    if root.turn != nil || root.hasStartingInbox { return .turnActive }
    return nil
  }

  var approvalPolicySwitchBlocker: HarnessApprovalPolicySwitchBlocker? {
    if closing { return .closing }
    if isApprovalPolicySwitching { return .switching }
    let root = rootSession
    if root.isModelSwitching { return .modelSwitching }
    if root.process != .ready || root.connection == nil { return .notReady }
    return nil
  }

  /// 稼働中ターン・起動中接続・開始待ち受信箱があるか（静止した膠着やターン非実行の質問待ちを除外する中断専用述語）。
  var hasRunningTurn: Bool {
    guard !closing else { return false }
    return sessionList.contains { session in
      session.turn != nil || session.opening || session.process == .connecting
        || session.hasStartingInbox
    }
  }

  /// 親セッションのターン実行中・モデル／承認ポリシー切替中・未準備中に受信箱へ待機している利用者入力（表示原文）。
  var queuedHumanInputs: [String] {
    guard !closing else { return [] }
    let root = rootSession
    guard
      root.turn != nil || root.isModelSwitching || isApprovalPolicySwitching
        || root.process != .ready
    else { return [] }
    return root.inbox.compactMap { item in
      switch item.delivery.kind {
      case .human, .skill: item.delivery.shown
      default: nil
      }
    }
  }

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
