import Foundation

enum HarnessQuotaVerificationResult: Equatable, Sendable {
  case verified
  case quotaStillExhausted
  case aborted
}

typealias HarnessQuotaVerifier =
  @MainActor (HarnessACPConnection) async -> HarnessQuotaVerificationResult

enum HarnessAutoSwitchResult: Equatable {
  case switched
  case quotaStillExhausted
  case failed(String)
  case aborted
}

extension HarnessSession {
  func attemptResumeConnection(
    modelOverride: String?,
    verifyQuota: HarnessQuotaVerifier?
  ) async -> HarnessAutoSwitchResult {
    guard let host, !stopped, !host.isClosing, !isRoot, process == .none, agentSessionId != nil
    else { return .aborted }
    activeConnectCount += 1
    defer { activeConnectCount -= 1 }
    let task = beginConnectTask(host: host, resumed: true, modelOverride: modelOverride)
    let token = connectionToken
    let established: EstablishedConnection
    do {
      established = try await task.value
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
      verifyQuota: verifyQuota)
  }

  private func confirmResumeConnection(
    _ conn: HarnessACPConnection,
    prepared: PreparedConnection,
    token: UInt64,
    host: HarnessSessionHost,
    verifyQuota: HarnessQuotaVerifier?
  ) async -> HarnessAutoSwitchResult {
    func isCurrent() -> Bool { !stopped && !host.isClosing && connectionToken == token }
    guard isCurrent() else {
      await abortEstablishedConnection(
        conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
      return .aborted
    }
    if let verifyQuota {
      let result = await verifyQuota(conn)
      guard isCurrent() else {
        await abortEstablishedConnection(
          conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
        return .aborted
      }
      guard result == .verified else {
        await abortEstablishedConnection(
          conn, server: prepared.server, token: token, error: HarnessHubError.hubClosed)
        host.onSessionStateChanged(self)
        return result == .aborted ? .aborted : .quotaStillExhausted
      }
    }
    completeConnection(conn, prepared: prepared, resumed: true, host: host)
    return .switched
  }
}
