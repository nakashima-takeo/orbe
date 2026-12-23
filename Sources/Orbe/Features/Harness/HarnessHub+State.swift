import Foundation

extension HarnessSessionState {
  /// 稼働系 5 状態（接続・作業・回復待ち・子待ち・親待ち）。
  var isWorkingState: Bool {
    switch self {
    case .connecting, .working, .waitingRecovery, .waitingChild, .waitingParent:
      true
    case .permission, .waitingUser, .done, .cancelled, .failed, .idle:
      false
    }
  }

  /// 能動実行 3 状態（接続・作業・回復待ち）。
  var isActiveExecution: Bool {
    switch self {
    case .connecting, .working, .waitingRecovery:
      true
    case .permission, .waitingUser, .waitingParent, .waitingChild, .done, .cancelled, .failed,
      .idle:
      false
    }
  }

  /// 入力待ち 2 状態（許可待ち・質問待ち）。
  var isWaitingInput: Bool {
    switch self {
    case .permission, .waitingUser:
      true
    case .connecting, .working, .waitingRecovery, .waitingParent, .waitingChild, .done, .cancelled,
      .failed, .idle:
      false
    }
  }

  /// 終了・タブ閉鎖・workspace 削除時に確認を求める稼働中・待ち中状態か（11 値網羅）。
  var requiresCloseConfirmation: Bool {
    isWorkingState || isWaitingInput
  }
}

extension HarnessHub {
  var isModelSwitching: Bool { !closing && rootSession.isModelSwitching }
  var isApprovalPolicySwitching: Bool { !closing && approvalPolicySwitchTarget != nil }

  var modelSwitchBlocker: HarnessModelSwitchBlocker? {
    if closing { return .closing }
    let root = rootSession
    if root.isModelSwitching || root.isHandoffInProgress || root.recoveryWait?.isProbing == true {
      return .switching
    }
    if isApprovalPolicySwitching { return .approvalPolicySwitching }
    if root.process != .ready || root.connection == nil { return .notReady }
    // 回復待ちの親は未配信の入力を持ったまま手動で切り替えられる（確定と同時に回復待ちを解く）。
    if root.turn != nil || root.hasPendingTurnContinuation
      || (root.hasStartingInbox && root.recoveryWait == nil)
    {
      return .turnActive
    }
    return nil
  }

  var approvalPolicySwitchBlocker: HarnessApprovalPolicySwitchBlocker? {
    if closing { return .closing }
    if isApprovalPolicySwitching { return .switching }
    let root = rootSession
    if sessionList.contains(where: { $0.isModelSwitching || $0.isHandoffInProgress }) {
      return .modelSwitching
    }
    if root.process != .ready || root.connection == nil { return .notReady }
    return nil
  }

  var isParentHandoffInProgress: Bool { !closing && rootSession.isHandoffInProgress }

  /// 別 CLI への親ハンドオフの拒否理由。同一 CLI のモデル切替の拒否理由を必ず含む上位集合で、
  /// さらに未回答の問い合わせと、子孫の稼働・待ち・未フラッシュの組・停止処理中セッションを拒否する。
  /// 開始を伴わない保留項目（中断通知や復元済みの未配信項目）だけが残る休止子はブロックしない。
  var parentHandoffBlocker: HarnessParentHandoffBlocker? {
    if let blocker = modelSwitchBlocker { return HarnessParentHandoffBlocker(blocker) }
    if !inquiryQueue.isEmpty { return .pendingInquiries }
    let hasNonQuiescentDescendant = sessionList.dropFirst().contains { session in
      session.turn != nil || session.hasStartingInbox || session.hasPendingTurnContinuation
        || !session.waits.isEmpty || !session.heldReports.isEmpty
        || session.isPreTurnApprovalSyncing || session.isAdapterInUse
        || session.recoveryWait != nil
    }
    if !rootSession.waits.isEmpty || !groupTracker.isEmpty || !stoppingSessions.isEmpty
      || hasNonQuiescentDescendant
    {
      return .activeChildrenOrWaits
    }
    return nil
  }

  /// 承認ポリシー変更が次ターン反映となる CLI（`codex` / `agy`）の進行中ターンが存在するか。
  var hasRunningNextTurnApprovalSession: Bool {
    guard !closing else { return false }
    return sessionList.contains { session in
      session.kind.approvalModeAppliesOnNextTurn
        && session.turn != nil
        && session.turn?.cancelled == nil
        && session.turn?.forcedFailureReason == nil
    }
  }

  /// `Allow all` から引き下げた後も、実効権限が `Allow all` のまま進行中の `codex` / `agy` セッションが残存しているか。
  var hasUnappliedStrictApprovalDowngrade: Bool {
    guard !closing, approvalPolicy != .never else { return false }
    return sessionList.contains { session in
      guard session.kind.approvalModeAppliesOnNextTurn,
        let turn = session.turn,
        turn.cancelled == nil,
        turn.forcedFailureReason == nil,
        let startedMode = turn.startedApprovalMode
      else { return false }
      return session.kind.effectiveApprovalPolicy(forACPMode: startedMode) == .never
    }
  }

  /// 稼働中ターン・起動中接続・開始待ち受信箱・回復待ちがあるか（静止した膠着やターン非実行の質問待ちを除外する
  /// 中断専用述語）。
  var hasRunningTurn: Bool {
    guard !closing else { return false }
    return sessionList.contains { session in
      session.turn != nil || session.opening || session.isConnecting || session.hasStartingInbox
        || session.hasPendingTurnContinuation || session.recoveryWait != nil
    }
  }

  /// いま送った利用者入力が予約になるか（親セッションのターン実行中・モデル／承認ポリシー切替中・未準備中）。
  /// 子・孫の稼働や未回答の問い合わせだけのときと、新しい入力が待機を解く回復待ちの間は、すぐ配信するため含めない。
  var queuesHumanInput: Bool {
    guard !closing else { return false }
    let root = rootSession
    return root.turn != nil || root.hasPendingTurnContinuation || root.isModelSwitching
      || root.isHandoffInProgress || isApprovalPolicySwitching || root.process != .ready
  }

  /// 親セッションの受信箱で待機している利用者入力（表示原文）。回復待ちの間は、配信を待つ古い入力も示す。
  var queuedHumanInputs: [String] {
    guard !closing, queuesHumanInput || rootSession.recoveryWait != nil else { return [] }
    return rootSession.inbox.compactMap { item in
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

  /// 親・子・孫および停止処理中セッションの主接続・親ハンドオフ接続・回収中接続のいずれかが指定種別のアダプタを使用中か。
  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    (sessionList + stoppingSessions).contains { $0.isKindInUse(kind) }
  }

  var hasAnyAdapterInUse: Bool {
    (sessionList + stoppingSessions).contains(where: \.isAdapterInUse)
  }

  var deadlockedChildIds: [String] {
    guard inquiryQueue.isEmpty else { return [] }
    let allQuiescent = sessionList.allSatisfy { session in
      session.turn == nil && !session.opening && session.process != .connecting
        && !session.hasStartingInbox && !session.hasPendingTurnContinuation
        && session.recoveryWait == nil
        && !session.waits.contains { if case .user = $0 { true } else { false } }
    }
    guard allQuiescent else { return [] }
    return sessionList.filter { $0.waits.contains(.parent) }.map(\.id)
  }

  var liveProgresses: [HarnessSessionLiveProgress] {
    sessionList.map { session in
      session.liveProgress(hasPermission: inquiryQueue.hasPermission(forSession: session.id))
    }
  }

  func liveProgress(forSession id: String) -> HarnessSessionLiveProgress? {
    guard let session = sessionById[id] else { return nil }
    return session.liveProgress(hasPermission: inquiryQueue.hasPermission(forSession: id))
  }

  func liveThoughtExcerpt(forSession id: String) -> String? {
    guard let session = sessionById[id] else { return nil }
    return session.liveThoughtExcerpt(hasPermission: inquiryQueue.hasPermission(forSession: id))
  }

  func syncLiveProgressBaseline() {
    let current = now()
    var next: [String: HarnessSessionLiveProgress] = [:]
    next.reserveCapacity(sessionList.count)
    for session in sessionList {
      session.syncActivityStartedAt(now: current)
      let hasPermission = inquiryQueue.hasPermission(forSession: session.id)
      next[session.id] = session.liveProgress(hasPermission: hasPermission)
    }
    lastLiveProgressById = next
  }

  func emitLiveProgressIfChanged(for session: HarnessSession) {
    let hasPermission = inquiryQueue.hasPermission(forSession: session.id)
    let progress = session.liveProgress(hasPermission: hasPermission)
    guard lastLiveProgressById[session.id] != progress else { return }
    lastLiveProgressById[session.id] = progress
    notify(.liveProgressChanged(progress))
  }
}
