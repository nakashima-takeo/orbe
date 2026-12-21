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
    inFlightHandoff?.prepared.task.cancel()
    connection?.cancel()
    cancelPendingTurnWork()
    pendingTurnContinuation = nil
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
      advanceConnectionToken()
      process = .closing
      await closeConnection(conn, kind: kind, server: server)
    }
    if let server = mcpServer {
      mcpServer = nil
      server.close()
    }
    if let host, !host.isClosing {
      emitEffect(transcript.closeRunning())
    }
    await waitForInFlightHandoffToSettle()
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

  /// 接続を `kind` 付きで回収中に登録し、プロセスグループの回収（`waitpid`）完了まで待つ。
  func closeConnection(
    _ conn: HarnessACPConnection,
    kind: HarnessAgentKind,
    server: HarnessMCPServer?
  ) async {
    registerClosingConnection(conn, kind: kind, server: server)
    await conn.close()
    server?.close()
    unregisterClosingConnection(conn, server: server)
  }

  /// 回収中の登録を同期で済ませてから裏で切断する（登録と主接続の差し替えの間に `isKindInUse` の隙間を作らない）。
  func beginBackgroundCloseConnection(
    _ conn: HarnessACPConnection,
    kind: HarnessAgentKind,
    server: HarnessMCPServer?
  ) {
    registerClosingConnection(conn, kind: kind, server: server)
    Task { @MainActor in
      await conn.close()
      server?.close()
      self.unregisterClosingConnection(conn, server: server)
    }
  }

  private func registerClosingConnection(
    _ conn: HarnessACPConnection,
    kind: HarnessAgentKind,
    server: HarnessMCPServer?
  ) {
    closingConnections.append(ClosingConnection(connection: conn, kind: kind))
    if let server { closingMCPServers.append(server) }
  }

  private func unregisterClosingConnection(
    _ conn: HarnessACPConnection,
    server: HarnessMCPServer?
  ) {
    closingConnections.removeAll { $0.connection === conn }
    if let server { closingMCPServers.removeAll { $0 === server } }
    guard closingConnections.isEmpty, !closeConnectionWaiters.isEmpty else { return }
    let waiters = closeConnectionWaiters
    closeConnectionWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  /// ターンに紐づく `await` 中の処理（`agy` の利用枠裏取り・非同期 MCP ツール）を打ち切る。
  func cancelPendingTurnWork() {
    agyVerifyTask?.cancel()
    guard !activeAsyncToolCancellers.isEmpty else { return }
    let cancellers = activeAsyncToolCancellers.values
    activeAsyncToolCancellers.removeAll()
    for cancel in cancellers {
      cancel()
    }
  }

  func signalImmediateStop() {
    stopped = true
    cancelPendingTurnWork()
    connectTask?.cancel()
    inFlightHandoff?.prepared.task.cancel()
    inFlightHandoff?.prepared.server.close()
    connection?.terminateSignalSync()
    for closing in closingConnections {
      closing.connection.terminateSignalSync()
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
        pendingTurnContinuation = nil
      }
      return false
    }
    let server = mcpServer
    connection = nil
    mcpServer = nil
    advanceConnectionToken()
    process = .closing
    await closeConnection(conn, kind: kind, server: server)
    return true
  }

  private func finalizeConnectionRelease(exited: Bool) {
    if process == .closing {
      process = .none
    }
    let hadPendingContinuation = pendingTurnContinuation != nil
    pendingTurnContinuation = nil
    if let host, !host.isClosing {
      emitEffect(transcript.closeRunning())
      transcript.resetConnectionToolTracking()
      appendCommitted(.released(exited: exited))
      if hadPendingContinuation, !stopped {
        fallbackCycle = FallbackCycleLedger()
        if waits.isEmpty {
          activityStartedAt = hasStartingInbox ? host.now() : nil
        }
        host.onSessionTurnEnded(
          self, result: .failed(.general(HarnessMessages.turnConnectionLostError)))
      }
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
