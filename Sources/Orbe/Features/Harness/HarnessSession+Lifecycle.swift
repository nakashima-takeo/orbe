import Foundation

extension HarnessSession {
  func open() async throws {
    guard !stopped, host?.isClosing == false else {
      throw HarnessHubError.hubClosed
    }
    if process == .ready { return }
    try await withCheckedThrowingContinuation { continuation in
      openContinuation = continuation
      opening = true
      reconcile()
    }
  }

  func reconcile() {
    guard pumpTask == nil, needsPumpStep() else { return }
    pumpTask = Task { @MainActor [weak self] in
      await self?.runPump()
    }
  }

  func stop(cancelGrace: TimeInterval = 0.5) async {
    stopped = true
    connectTask?.cancel()
    connection?.cancel()
    failOpen(HarnessHubError.hubClosed)

    if let runningPump = pumpTask {
      await Self.waitForTask(runningPump, grace: cancelGrace)
    }

    if let conn = connection {
      connection = nil
      connectionToken &+= 1
      process = .closing
      await conn.close()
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

  func failOpen(_ error: Error) {
    opening = false
    guard let continuation = openContinuation else { return }
    openContinuation = nil
    continuation.resume(throwing: error)
  }

  private func succeedOpen() {
    opening = false
    guard let continuation = openContinuation else { return }
    openContinuation = nil
    continuation.resume()
  }

  private func needsPumpStep() -> Bool {
    if process == .ready, stopped || (connection?.hasExited ?? true) { return true }
    if stopped { return false }
    if process == .none, opening || (!isRoot && hasStartingInbox) { return true }
    if process == .ready, hasStartingInbox { return true }
    if process == .ready, !isRoot, waits.isEmpty { return true }
    return false
  }

  private func runPump() async {
    defer { pumpTask = nil }
    while true {
      if process == .ready, stopped || (connection?.hasExited ?? true) {
        if isRoot, !stopped, let conn = connection, conn.hasExited {
          let reason =
            conn.ioQueue.sync { conn.exitReason }
            ?? HarnessACPExitReason(cause: nil, exitCode: nil, signal: nil, stderrTail: "")
          if reason.cause != .requested {
            host?.onTopSessionExited(reason)
            return
          }
        }
        let exited = !stopped && (connection?.hasExited ?? false)
        await releaseConnection(exited: exited)
        continue
      }
      if stopped { return }
      if process == .none, opening || (!isRoot && hasStartingInbox) {
        await connectConnection()
        continue
      }
      if process == .ready, hasStartingInbox {
        await runTurn()
        continue
      }
      if process == .ready, !isRoot, waits.isEmpty {
        await releaseConnection(exited: false)
        continue
      }
      return
    }
  }

  private struct PreparedConnection {
    let role: HarnessRoleDefinition?
    let toolNames: [String]
    let server: HarnessMCPServer
    let options: HarnessACPStartOptions
  }

  private func connectConnection() async {
    guard let host, !stopped, !host.isClosing else {
      failOpen(HarnessHubError.hubClosed)
      return
    }
    if isRoot, !opening { return }
    let resumed = agentSessionId != nil
    let prepared: PreparedConnection
    do {
      prepared = try prepareConnection(host: host, resumed: resumed)
    } catch {
      handleConnectFailure(error, server: nil, token: connectionToken)
      return
    }

    process = .connecting
    connectionToken &+= 1
    let token = connectionToken
    mcpServer = prepared.server
    host.onSessionStateChanged(self)

    let events = makeACPEvents(token: token)
    let task = Task { try await HarnessACPConnection.start(prepared.options, events: events) }
    connectTask = task

    do {
      let conn = try await task.value
      connectTask = nil
      guard !stopped, !host.isClosing, connectionToken == token else {
        await abortEstablishedConnection(conn, server: prepared.server)
        return
      }
      completeConnection(conn, prepared: prepared, resumed: resumed, host: host)
    } catch {
      connectTask = nil
      handleConnectFailure(error, server: prepared.server, token: token)
    }
  }

  private func prepareConnection(
    host: HarnessSessionHost,
    resumed: Bool
  ) throws -> PreparedConnection {
    let roleDef = try resolveRoleForConnect(host: host, resumed: resumed)
    let command = try host.adapterLauncher(kind)
    let exposed = host.makeToolExposure(for: self, role: roleDef)
    let server = try HarnessMCPServer(
      exposure: exposed.exposure,
      relayBinaryPath: host.relayBinaryPath
    )
    let systemPrompt = host.contextProvider.composeSystemPrompt(kind: kind, role: roleDef)
    let initialModel = resumed ? currentModel : requestedInitialModel
    let options = HarnessACPStartOptions(
      kind: kind,
      executable: command.executable,
      arguments: command.arguments,
      cwd: host.cwd,
      environment: command.environment,
      systemPrompt: systemPrompt,
      mcpServers: [server.mcpServerSpec],
      initialModel: initialModel,
      resumeSessionId: agentSessionId,
      deliveryQueue: .main,
      timing: host.processTiming
    )
    return PreparedConnection(
      role: roleDef,
      toolNames: exposed.toolNames,
      server: server,
      options: options
    )
  }

  private func resolveRoleForConnect(
    host: HarnessSessionHost,
    resumed: Bool
  ) throws -> HarnessRoleDefinition? {
    guard !isRoot else { return nil }
    guard let identity = roleIdentity else {
      throw HarnessHubError.roleUnavailable("子セッション \(id) の役割情報がありません。")
    }
    if !resumed, let snapshot = initialRoleDefinition {
      return snapshot
    }
    switch host.contextProvider.resolveRoleForResume(identity, callerRole: parent?.roleIdentity) {
    case .available(let definition):
      return definition
    case .unavailable(let reason):
      throw HarnessHubError.roleUnavailable(reason)
    }
  }

  private func abortEstablishedConnection(
    _ conn: HarnessACPConnection,
    server: HarnessMCPServer
  ) async {
    process = .closing
    await conn.close()
    server.close()
    if mcpServer === server { mcpServer = nil }
    process = .none
    failOpen(HarnessHubError.hubClosed)
  }

  private func completeConnection(
    _ conn: HarnessACPConnection,
    prepared: PreparedConnection,
    resumed: Bool,
    host: HarnessSessionHost
  ) {
    initialRoleDefinition = nil
    connection = conn
    agentSessionId = conn.sessionId
    let choice = conn.modelChoice()
    latestModelChoice = choice
    currentModel =
      conn.info.initialModel?.actual ?? choice?.currentValue ?? currentModel
      ?? requestedInitialModel
    process = .ready
    opening = false

    let connectedEntry = HarnessConnectedEntry(
      resumed: resumed,
      agent: conn.info.name,
      version: conn.info.version,
      role: role,
      roleSource: roleSource,
      systemPromptDelivery: conn.info.systemPromptDelivery,
      tools: prepared.toolNames,
      allowedSkills: prepared.role?.allowedSkills,
      allowedRoles: prepared.role?.allowedRoles,
      model: currentModel
    )
    appendCommitted(.connected(connectedEntry))
    host.onSessionConnected(self, modelChoice: choice)
    succeedOpen()
    host.onSessionStateChanged(self)
  }

  private func handleConnectFailure(
    _ error: Error,
    server: HarnessMCPServer?,
    token: UInt64
  ) {
    server?.close()
    if let server, mcpServer === server { mcpServer = nil }
    process = .none
    if openContinuation != nil {
      failOpen(error)
      host?.onSessionStateChanged(self)
      return
    }
    opening = false
    guard let host, !stopped, !host.isClosing, connectionToken == token else { return }
    if agentSessionId == nil {
      hasFailedInitialConnect = true
    }
    let hadStarting = hasStartingInbox
    inbox.removeAll()
    if !isRoot, hadStarting {
      host.onChildConnectFailed(self, reason: Self.describeError(error))
    }
    host.onSessionStateChanged(self)
  }

  private static func waitForTask(_ task: Task<Void, Never>, grace: TimeInterval) async {
    guard grace > 0 else { return }
    let nanos = UInt64(min(grace, 60) * 1_000_000_000)
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await task.value }
      group.addTask { try? await Task.sleep(nanoseconds: nanos) }
      _ = await group.next()
      group.cancelAll()
    }
  }

  static func describeError(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? String(describing: error)
  }
}
