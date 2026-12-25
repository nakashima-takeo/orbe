import Foundation

extension HarnessHub {
  struct ActivePermissionHook {
    let sessionId: String
    let cancel: () -> Void
  }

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

  func cancelPermissionHooks(where includes: (String) -> Bool = { _ in true }) {
    for hook in activePermissionHooks.values where includes(hook.sessionId) {
      hook.cancel()
    }
  }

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
