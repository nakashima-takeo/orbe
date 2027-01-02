import Foundation

enum HarnessQuotaVerificationResult: Equatable, Sendable {
  case verified
  case notSelected
  case aborted
}

struct HarnessQuotaVerifier {
  let isCurrent: @MainActor () -> Bool
  let verify: @MainActor (HarnessACPConnection) async -> HarnessQuotaVerificationResult
}

enum HarnessAutoSwitchResult: Equatable {
  case switched
  case notSelected
  case failed(String)
  case aborted
}

extension HarnessSession {
  struct AgentSession {
    private(set) var id: String?
    private var agyCommands: [String: HarnessAdapterCommand] = [:]

    init(restored: String?) {
      id = restored
    }

    mutating func connect(_ connection: HarnessACPConnection, isChild: Bool) {
      id = connection.sessionId
      if isChild, connection.kind == .agy {
        agyCommands[connection.sessionId] = connection.adapterCommand
      }
    }

    mutating func rewind(to sessionId: String) {
      id = sessionId
    }

    var agyResumeTarget: HarnessSessionRecoveryWait.ResumeTarget? {
      guard let id, let command = agyCommands[id] else { return nil }
      return .init(sessionId: id, command: command)
    }
  }

  var agentSessionId: String? { agentSession.id }

  var agyResumeTarget: HarnessSessionRecoveryWait.ResumeTarget? {
    kind == .agy ? agentSession.agyResumeTarget : nil
  }

  func attemptResumeConnection(
    modelOverride: String?,
    quotaVerifier: HarnessQuotaVerifier?
  ) async -> HarnessAutoSwitchResult {
    guard let host, !stopped, !host.isClosing, !isRoot, process == .none, agentSessionId != nil
    else { return .aborted }
    activeConnectCount += 1
    defer { activeConnectCount -= 1 }
    let task = beginConnectTask(host: host, resumed: true, modelOverride: modelOverride)
    let token = connectionToken
    defer { clearPendingConnect(token: token) }
    let established: EstablishedConnection
    do {
      established = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      if connectTask == task { connectTask = nil }
    } catch {
      if connectTask == task { connectTask = nil }
      guard connectionToken == token, !stopped, !host.isClosing else { return .aborted }
      process = .none
      host.onSessionStateChanged(self)
      return error is CancellationError ? .aborted : .failed(Self.describeError(error))
    }
    return await confirmResumeConnection(
      established.connection, prepared: established.prepared, token: token, host: host,
      quotaVerifier: quotaVerifier)
  }

  private func confirmResumeConnection(
    _ conn: HarnessACPConnection,
    prepared: PreparedConnection,
    token: UInt64,
    host: HarnessSessionHost,
    quotaVerifier: HarnessQuotaVerifier?
  ) async -> HarnessAutoSwitchResult {
    func isCurrent() -> Bool {
      !stopped && !host.isClosing && connectionToken == token && quotaVerifier?.isCurrent() != false
    }
    guard isCurrent() else {
      await abortEstablishedConnection(
        conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
      return .aborted
    }
    if let quotaVerifier {
      let result = await quotaVerifier.verify(conn)
      guard isCurrent() else {
        await abortEstablishedConnection(
          conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
        return .aborted
      }
      guard result == .verified else {
        await abortEstablishedConnection(
          conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
        host.onSessionStateChanged(self)
        return result == .aborted ? .aborted : .notSelected
      }
    }
    completeConnection(conn, prepared: prepared, resumed: true, host: host)
    return .switched
  }
}
