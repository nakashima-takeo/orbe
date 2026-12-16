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
    await waitForActiveCloseConnections()
    process = .none
  }

  func releaseConnection(exited: Bool, expectedToken: UInt64? = nil) async {
    guard await detachAndCloseConnection(expectedToken: expectedToken) else { return }
    finalizeConnectionRelease(exited: exited)
  }

  /// 失敗子隔離用の単一接続解放口。開始時の `connectionToken`（進行中ターン時は対象 `pumpTask` も）を
  /// 照合し、再接続済み新接続の誤切断や `.closing` / `.connecting` の上書きを防ぐ。
  func isolateConnection(
    expectedToken: UInt64,
    expectedPump: Task<Void, Never>?,
    cancelGrace: TimeInterval
  ) async {
    guard !stopped, host?.isClosing != true else { return }
    if let expectedPump {
      if pumpTask == expectedPump {
        await Self.waitForTask(expectedPump, grace: cancelGrace)
      }
      guard !stopped, host?.isClosing != true else { return }
      if pumpTask == expectedPump {
        guard connectionToken == expectedToken else { return }
        let detached = await detachAndCloseConnection(expectedToken: expectedToken)
        if pumpTask == expectedPump {
          await expectedPump.value
        }
        if detached {
          finalizeConnectionRelease(exited: false)
        }
        return
      }
    }
    guard !stopped, host?.isClosing != true, connectionToken == expectedToken else { return }
    await releaseConnection(exited: false, expectedToken: expectedToken)
  }

  func closeConnection(_ conn: HarnessACPConnection, server: HarnessMCPServer?) async {
    closingConnections.append(conn)
    if let server { closingMCPServers.append(server) }
    defer {
      closingConnections.removeAll { $0 === conn }
      if let server { closingMCPServers.removeAll { $0 === server } }
      if closingConnections.isEmpty, !closeConnectionWaiters.isEmpty {
        let waiters = closeConnectionWaiters
        closeConnectionWaiters.removeAll()
        for waiter in waiters {
          waiter.resume()
        }
      }
    }
    await conn.close()
    server?.close()
  }

  func signalImmediateStop() {
    stopped = true
    connectTask?.cancel()
    connection?.terminateSignalSync()
    for conn in closingConnections {
      conn.terminateSignalSync()
    }
    if let server = mcpServer {
      mcpServer = nil
      server.close()
    }
    if !closingMCPServers.isEmpty {
      let servers = closingMCPServers
      closingMCPServers.removeAll()
      for server in servers {
        server.close()
      }
    }
  }

  private func waitForActiveCloseConnections() async {
    while !closingConnections.isEmpty {
      await withCheckedContinuation { continuation in
        closeConnectionWaiters.append(continuation)
      }
    }
  }

  private func detachAndCloseConnection(expectedToken: UInt64? = nil) async -> Bool {
    if let expectedToken, connectionToken != expectedToken {
      return false
    }
    guard let conn = connection else {
      if expectedToken == nil, process != .connecting, process != .closing {
        process = .none
      }
      return false
    }
    let server = mcpServer
    connection = nil
    mcpServer = nil
    connectionToken &+= 1
    process = .closing
    await closeConnection(conn, server: server)
    return true
  }

  private func finalizeConnectionRelease(exited: Bool) {
    if process == .closing {
      process = .none
    }
    if let host, !host.isClosing {
      emitEffect(transcript.closeRunning())
      transcript.resetConnectionToolTracking()
      appendCommitted(.released(exited: exited))
      host.onSessionStateChanged(self)
    } else {
      transcript.resetConnectionToolTracking()
    }
  }

  @MainActor
  private final class GraceWaiter {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
      self.continuation = continuation
    }

    func resume() {
      guard let continuation else { return }
      self.continuation = nil
      continuation.resume()
    }
  }

  /// `await task.value` は待機側タスクのキャンセルで中断されないため、
  /// 猶予経過時に完了を待たず先行復帰できるよう非構造化待機で競合させる。
  private static func waitForTask(_ task: Task<Void, Never>, grace: TimeInterval) async {
    guard grace > 0 else { return }
    let seconds = min(grace, 60)
    await withCheckedContinuation { continuation in
      let waiter = GraceWaiter(continuation)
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
