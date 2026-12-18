import Foundation

extension HarnessHub {
  /// `await` を挟むツールの実行口。DB の一括書き込みを開かず、開始前と復帰後の双方で接続世代・中断・終了を
  /// 検証する。中断・停止・接続世代交代では実行中の処理を即座に打ち切る。通常のツール履歴へ記録されるため、
  /// 拒否時に `.toolRejected` を残さない。
  func makeAsyncToolHandler<Input: Sendable>(
    session: HarnessSession,
    token: UInt64,
    execute: @escaping @MainActor (HarnessHub, Input) async throws -> String
  ) -> (Input) async throws -> String {
    { [weak self, weak session] input in
      try await Self.runAsyncTool(
        hub: self, session: session, token: token, input: input, execute: execute)
    }
  }

  private static func runAsyncTool<Input: Sendable>(
    hub: HarnessHub?,
    session: HarnessSession?,
    token: UInt64,
    input: Input,
    execute: @escaping @MainActor (HarnessHub, Input) async throws -> String
  ) async throws -> String {
    guard let hub, let session else { throw HarnessHubError.hubClosed }
    try hub.validateAsyncToolCall(session: session, token: token)
    let task = Task { @MainActor in try await execute(hub, input) }
    let id = UUID()
    session.activeAsyncToolCancellers[id] = { task.cancel() }
    defer { session.activeAsyncToolCancellers[id] = nil }
    let outcome: Result<String, Error>
    do {
      outcome = .success(
        try await withTaskCancellationHandler {
          try await task.value
        } onCancel: {
          task.cancel()
        })
    } catch {
      outcome = .failure(error)
    }
    try hub.validateAsyncToolCall(session: session, token: token)
    return try outcome.get()
  }

  private func validateAsyncToolCall(session: HarnessSession, token: UInt64) throws {
    guard !closing else { throw HarnessHubError.hubClosed }
    guard !Task.isCancelled, session.isActiveConnection(token: token) else {
      throw CancellationError()
    }
    guard session.acceptsTools else {
      throw HarnessHubError.toolRejected(
        message: HarnessMessages.interruptedToolError, reason: .interrupted)
    }
  }
}
