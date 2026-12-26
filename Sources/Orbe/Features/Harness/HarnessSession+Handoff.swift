import Foundation

extension HarnessSession {
  struct ClosingConnection {
    let connection: HarnessACPConnection
    let kind: HarnessAgentKind
  }

  struct InFlightHandoff {
    let kind: HarnessAgentKind
    let token: UInt64
    let task: Task<EstablishedHandoff, Error>
    var server: HarnessMCPServer?
    var cancelledByInterrupt = false
  }

  struct HandoffRequest {
    let targetKind: HarnessAgentKind
    let initialModel: String?
    let initialModelMode: HarnessACPInitialModelMode
    let extractContext: @MainActor () -> HarnessHandoffContext?
  }

  struct PreparedHandoff {
    let kind: HarnessAgentKind
    let token: UInt64
    let server: HarnessMCPServer
    let options: HarnessACPStartOptions
    let context: HarnessHandoffContext?
    let approvalPolicy: HarnessApprovalPolicy
    let approvalPolicyRevision: UInt64
    let excludedMCPServers: [HarnessExcludedMCPServer]
  }

  struct EstablishedHandoff {
    let connection: HarnessACPConnection
    let prepared: PreparedHandoff
  }

  struct CommittedHandoff {
    let connected: HarnessConnectedEntry
    let approvalFallback: HarnessApprovalPolicyEntry?
    let modelFallback: HarnessModelEntry?
    let choice: HarnessModelChoice?
  }

  var isPrimaryConnectionInUse: Bool {
    process != .none || opening || connection != nil || connectTask != nil
      || activeConnectCount > 0
  }

  var isHandoffInProgress: Bool { inFlightHandoff != nil }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    (self.kind == kind && isPrimaryConnectionInUse)
      || inFlightHandoff?.kind == kind
      || closingConnections.contains { $0.kind == kind }
  }

  func allocateConnectionToken() -> UInt64 {
    lastAllocatedConnectionToken &+= 1
    return lastAllocatedConnectionToken
  }

  func advanceConnectionToken() {
    connectionToken = allocateConnectionToken()
    cancelPendingTurnWork()
  }

  func beginHandoffConnection(
    host: HarnessSessionHost,
    request: HandoffRequest
  ) -> Task<EstablishedHandoff, Error> {
    let token = allocateConnectionToken()
    let task = Task {
      let command = try await Self.launchCommand(of: request.targetKind, host: host)
      let prepared = try host.contextProvider.withConnectionContext {
        try prepareHandoff(host: host, command: command, request: request, token: token)
      }
      inFlightHandoff?.server = prepared.server
      do {
        let connection = try await HarnessACPConnection.start(
          prepared.options, events: makeACPEvents(token: token))
        return EstablishedHandoff(connection: connection, prepared: prepared)
      } catch {
        prepared.server.close()
        throw error
      }
    }
    inFlightHandoff = InFlightHandoff(kind: request.targetKind, token: token, task: task)
    return task
  }

  private func prepareHandoff(
    host: HarnessSessionHost,
    command: HarnessAdapterCommand,
    request: HandoffRequest,
    token: UInt64
  ) throws -> PreparedHandoff {
    let targetKind = request.targetKind
    let roleDef = try resolveRoleForConnect(host: host, resumed: true)
    let context = request.extractContext()
    let exposure = host.makeToolExposure(for: self, token: token)
    let server = try HarnessMCPServer(exposure: exposure, relayBinaryPath: host.relayBinaryPath)
    let basePrompt = host.contextProvider.composeSystemPrompt(
      kind: targetKind,
      session: .forSession(isRoot: isRoot, role: roleDef, canSpawnAgent: canSpawnChildByDepth))
    let systemPrompt = Self.systemPrompt(basePrompt, handoffBlock: context?.promptBlock)
    let mcp = Self.resolveMCPServers(host: host, harnessServer: server, command: command)
    let approvalPolicy = host.approvalPolicy
    let options = HarnessACPStartOptions(
      kind: targetKind,
      executable: command.executable,
      arguments: command.arguments,
      cwd: host.cwd,
      environment: command.environment,
      systemPrompt: systemPrompt,
      mcpServers: mcp.servers,
      initialModel: request.initialModel,
      initialModelMode: request.initialModelMode,
      effortRule: effortRule(.newSession(nil)),
      preferredApprovalModes: targetKind.preferredACPModes(for: approvalPolicy),
      fallbackApprovalModes: [],
      resumeSessionId: nil,
      deliveryQueue: .main,
      timing: host.processTiming,
      processRecorder: host.processRecorder
    )
    return PreparedHandoff(
      kind: targetKind, token: token, server: server, options: options, context: context,
      approvalPolicy: approvalPolicy, approvalPolicyRevision: host.approvalPolicyRevision,
      excludedMCPServers: mcp.excluded)
  }

  static func systemPrompt(_ base: String, handoffBlock: String?) -> String {
    guard let handoffBlock else { return base }
    return base.isEmpty ? handoffBlock : base + "\n\n" + handoffBlock
  }

  func commitHandoff(
    _ newConn: HarnessACPConnection,
    replacing oldConn: HarnessACPConnection?,
    prepared: PreparedHandoff
  ) -> CommittedHandoff {
    let oldServer = mcpServer
    let oldKind = kind
    connectionToken = prepared.token
    kind = prepared.kind
    connection = newConn
    mcpServer = prepared.server
    agentSessionId = newConn.sessionId
    requestedInitialModel = nil
    contextUsage = nil
    if let latest = newConn.latestQuotaStatus {
      host?.onSessionUsageSignal(.quotaStatusUpdated(kind: kind, status: latest))
    }
    let choice = newConn.modelChoice()
    latestModelChoice = choice
    desiredEffort = newConn.info.effort
    let modelFallback = resolveHandoffModelOutcome(newConn.info.initialModel, choice: choice)
    appliedApprovalRevision = prepared.approvalPolicyRevision
    emitEffect(transcript.closeRunning())
    if let oldConn {
      beginBackgroundCloseConnection(oldConn, kind: oldKind, server: oldServer)
    } else {
      oldServer?.close()
      process = .ready
      initialRoleDefinition = nil
    }
    clearInFlightHandoff()
    let connected = HarnessConnectedEntry(
      resumed: false,
      agent: newConn.info.name,
      version: newConn.info.version,
      role: role,
      roleSource: roleSource,
      systemPromptDelivery: newConn.info.systemPromptDelivery,
      tools: prepared.server.exposedToolNames,
      model: currentModel,
      excludedMCPServers: HarnessExcludedMCPServer.merged(
        prepared.excludedMCPServers, httpUnsupported: newConn.info.excludedHTTPMCPServers)
    )
    return CommittedHandoff(
      connected: connected,
      approvalFallback: Self.makeApprovalFallbackEntry(
        newConn.info.initialApprovalMode, policy: prepared.approvalPolicy),
      modelFallback: modelFallback,
      choice: choice
    )
  }

  func abandonHandoff(_ established: EstablishedHandoff) async {
    let prepared = established.prepared
    await closeConnection(established.connection, kind: prepared.kind, server: prepared.server)
    clearInFlightHandoff()
  }

  func replaceUnmaterializedHistory(with committed: CommittedHandoff) {
    transcript.resetForUnmaterializedHandoff()
    appendCommitted(.connected(committed.connected))
    if let approvalFallback = committed.approvalFallback {
      appendCommitted(.approvalPolicy(approvalFallback))
    }
    if let modelFallback = committed.modelFallback {
      appendCommitted(.model(modelFallback))
    }
  }

  func cancelInFlightHandoff() {
    guard inFlightHandoff != nil else { return }
    inFlightHandoff?.cancelledByInterrupt = true
    inFlightHandoff?.task.cancel()
  }

  func clearInFlightHandoff() {
    inFlightHandoff = nil
    guard !handoffSettleWaiters.isEmpty else { return }
    let waiters = handoffSettleWaiters
    handoffSettleWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  func waitForInFlightHandoffToSettle() async {
    while inFlightHandoff != nil {
      await withCheckedContinuation { continuation in
        handoffSettleWaiters.append(continuation)
      }
    }
  }

  private func resolveHandoffModelOutcome(
    _ outcome: HarnessACPInitialModelOutcome?,
    choice: HarnessModelChoice?
  ) -> HarnessModelEntry? {
    switch outcome {
    case .applied(_, let actual):
      currentModel = actual
      return nil
    case .fallback(let requested, let actual, let reason):
      currentModel = actual
      return HarnessModelEntry(
        result: .fallback,
        requested: requested,
        current: actual,
        options: choice?.options ?? [],
        error: Self.formatFallbackReason(requested: requested, actual: actual, reason: reason)
      )
    case nil:
      currentModel = choice?.currentValue
      return nil
    }
  }
}
