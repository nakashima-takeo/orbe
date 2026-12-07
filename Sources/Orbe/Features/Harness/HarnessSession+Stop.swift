import Foundation

extension HarnessSession {
  /// 並行呼び出しを単一 `stopTask` へ合流し、`closeConnection` 完了まで全呼び出し元を待機させる。
  func stop(cancelGrace: TimeInterval = 0.5) async {
    if let existing = stopTask {
      await existing.value
      return
    }
    stopped = true
    connectTask?.cancel()
    connection?.cancel()
    failOpen(HarnessHubError.hubClosed)

    let task = Task { @MainActor in
      await self.performStop(cancelGrace: cancelGrace)
    }
    stopTask = task
    await task.value
    if stopTask == task {
      stopTask = nil
    }
  }

  private func performStop(cancelGrace: TimeInterval) async {
    if let runningPump = pumpTask {
      await Self.waitForTask(runningPump, grace: cancelGrace)
    }

    if let conn = connection {
      let server = mcpServer
      connection = nil
      mcpServer = nil
      connectionToken &+= 1
      process = .closing
      await closeConnection(conn, server: server)
    }
    if let server = mcpServer {
      mcpServer = nil
      server.close()
    }
    if let host, !host.isClosing {
      emitEffect(transcript.closeRunning())
    }
    if let remainingPump = pumpTask {
      await remainingPump.value
    }
    process = .none
  }

  @MainActor
  private final class GraceWaiter {
    private var continuation: CheckedContinuation<Void, Never>?

    func attach(_ continuation: CheckedContinuation<Void, Never>) {
      self.continuation = continuation
    }

    func resume() {
      guard let continuation else { return }
      self.continuation = nil
      continuation.resume()
    }
  }

  private static func waitForTask(_ task: Task<Void, Never>, grace: TimeInterval) async {
    guard grace > 0 else { return }
    let seconds = min(grace, 60)
    let waiter = GraceWaiter()
    await withCheckedContinuation { continuation in
      waiter.attach(continuation)
      let timer = Task { @MainActor in
        try? await Task.sleep(for: .seconds(seconds))
        waiter.resume()
      }
      Task { @MainActor in
        await task.value
        timer.cancel()
        waiter.resume()
      }
    }
  }
}
