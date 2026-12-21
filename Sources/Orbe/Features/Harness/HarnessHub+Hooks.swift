import Foundation

/// 統一ライフサイクルフックの発火と、`PermissionRequest` フックの取消・承認ポリシー切替との同期。
extension HarnessHub {
  /// 実行中の `PermissionRequest` フック 1 件を取り消す処理（子プロセスへ SIGTERM を送り、以降のハンドラを起動しない）。
  struct ActivePermissionHook {
    let sessionId: String
    let cancel: () -> Void
  }

  /// `Allow all` から厳しい承認ポリシーへ切り替えている途中（自動許可もフックの評価もしない）。
  var isStricteningFromNever: Bool {
    approvalPolicy == .never && (approvalPolicySwitchTarget.map { $0 != .never } ?? false)
  }

  func hookContext(for session: HarnessSession) -> HarnessHookSessionContext {
    HarnessHookSessionContext(
      conversationId: conversationId,
      sessionId: session.id,
      cwd: cwd,
      kind: session.kind,
      isRoot: session.isRoot,
      role: session.isRoot ? nil : session.role
    )
  }

  func emitHook(_ notification: HarnessHookNotification, for session: HarnessSession) {
    guard let hookRunner, !hookRunner.isTerminating, !closing else { return }
    hookRunner.emit(
      notification, context: hookContext(for: session),
      source: contextProvider.captureHookResolutionSource())
  }

  /// 接続を確立した会話の終了を 1 回だけ通知する。終了処理（`prepareShutdown`）より先に呼ぶ。
  func emitSessionEndIfNeeded(reason: HarnessHookSessionEndReason) {
    guard hasEstablishedConnection, !didEmitSessionEnd, !closing else { return }
    didEmitSessionEnd = true
    emitHook(.sessionEnd(reason: reason), for: rootSession)
  }

  func evaluatePermissionHooks(
    _ payload: HarnessHookPermissionPayload, for session: HarnessSession
  ) async -> HarnessHookPermissionEvaluation {
    guard let hookRunner else { return .decided(.delegate) }
    let source = contextProvider.captureHookResolutionSource()
    guard !source.isEmpty else { return .decided(.delegate) }
    let token = HarnessHookRunner.CancellationToken()
    let id = UUID()
    activePermissionHooks[id] = ActivePermissionHook(sessionId: session.id) { token.cancel() }
    defer { activePermissionHooks.removeValue(forKey: id) }
    return await hookRunner.evaluatePermission(
      payload, context: hookContext(for: session), source: source, token: token)
  }

  /// 対象セッションで実行中の `PermissionRequest` フックを取り消す（評価は `.cancelled` で戻る）。
  func cancelPermissionHooks(where includes: (String) -> Bool = { _ in true }) {
    for hook in activePermissionHooks.values where includes(hook.sessionId) {
      hook.cancel()
    }
  }

  /// 厳しい承認ポリシーへの切替が終わるまで待つ。呼び出し元のタスクが取り消されたら即座に戻る。
  func waitForStricteningSwitch() async {
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard isStricteningFromNever, !closing, !Task.isCancelled else {
          continuation.resume()
          return
        }
        stricteningPermissionWaiters[id] = continuation
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.stricteningPermissionWaiters.removeValue(forKey: id)?.resume()
      }
    }
  }

  func resumeStricteningPermissionWaiters() {
    let waiters = stricteningPermissionWaiters.values
    stricteningPermissionWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }
}
