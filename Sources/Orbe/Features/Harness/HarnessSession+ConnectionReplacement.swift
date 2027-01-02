import Foundation

extension HarnessSession {
  @MainActor
  struct PendingCacheValidity {
    let customAdapterCommand: String?
    var validity: HarnessCacheValidityScope = .all
    weak var connection: HarnessACPConnection?

    mutating func expire(for scope: HarnessAdapterInvalidationScope) {
      validity.expire(for: scope, customAdapterCommand: customAdapterCommand)
      connection?.cacheValidity = validity
    }
  }

  struct PendingConnect {
    let token: UInt64
    let kind: HarnessAgentKind
    var cacheValidity: PendingCacheValidity
  }

  struct ClosingConnection {
    let connection: HarnessACPConnection
    let kind: HarnessAgentKind
  }

  enum ConnectionReplacementPurpose: Equatable, Sendable {
    case handoff
    case rewind
  }

  struct ConnectionReplacement {
    let purpose: ConnectionReplacementPurpose
    let kind: HarnessAgentKind
    let token: UInt64
    let task: Task<EstablishedReplacement, Error>
    var server: HarnessMCPServer?
    var isCancelledByInterrupt = false
    var pendingCacheValidity: PendingCacheValidity?
  }

  struct ConnectionReplacementRequest {
    let purpose: ConnectionReplacementPurpose
    let targetKind: HarnessAgentKind
    let opening: HarnessSessionOpening
    let initialModel: String?
    let initialModelMode: HarnessACPInitialModelMode
    let effortScene: HarnessEffortRule.Scene
    let extractContext: @MainActor () -> HarnessHandoffContext?
  }

  struct PreparedReplacement {
    let kind: HarnessAgentKind
    let token: UInt64
    let server: HarnessMCPServer
    let options: HarnessACPStartOptions
    let context: HarnessHandoffContext?
    let approvalPolicy: HarnessApprovalPolicy
    let approvalPolicyRevision: UInt64
    let excludedMCPServers: [HarnessExcludedMCPServer]
    let mcpConnectionNames: HarnessMCPConnectionNames
  }

  struct EstablishedReplacement {
    let connection: HarnessACPConnection
    let prepared: PreparedReplacement
  }

  struct CommittedReplacement {
    let connected: HarnessConnectedEntry
    let approvalFallback: HarnessApprovalPolicyEntry?
    let modelFallback: HarnessModelEntry?
    let choice: HarnessModelChoice?
  }

  var isPrimaryConnectionInUse: Bool {
    process != .none || opening || connection != nil || connectTask != nil
      || activeConnectCount > 0
  }

  var isReplacingConnection: Bool { connectionReplacement != nil }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    (self.kind == kind && isPrimaryConnectionInUse)
      || connectionReplacement?.kind == kind
      || closingConnections.contains { $0.kind == kind }
  }

  func expireCacheValidity(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope
  ) {
    if let conn = connection, conn.kind == kind {
      conn.cacheValidity.expire(
        for: scope, customAdapterCommand: conn.probeSource.customAdapterCommand)
    }
    if pendingConnect?.kind == kind {
      pendingConnect?.cacheValidity.expire(for: scope)
    }
    if connectionReplacement?.kind == kind {
      connectionReplacement?.pendingCacheValidity?.expire(for: scope)
    }
  }

  func applyPendingConnectValidity(to connection: HarnessACPConnection, token: UInt64) {
    guard pendingConnect?.token == token else {
      connection.cacheValidity = .only([])
      return
    }
    connection.cacheValidity = pendingConnect?.cacheValidity.validity ?? .only([])
    pendingConnect?.cacheValidity.connection = connection
  }

  func clearPendingConnect(token: UInt64) {
    if pendingConnect?.token == token { pendingConnect = nil }
  }

  func allocateConnectionToken() -> UInt64 {
    lastAllocatedConnectionToken &+= 1
    return lastAllocatedConnectionToken
  }

  func advanceConnectionToken() {
    connectionToken = allocateConnectionToken()
    cancelPendingTurnWork()
  }

  func beginConnectionReplacement(
    host: HarnessSessionHost,
    request: ConnectionReplacementRequest
  ) -> Task<EstablishedReplacement, Error> {
    let token = allocateConnectionToken()
    let task = Task {
      let command = try await Self.launchCommand(of: request.targetKind, host: host)
      if connectionReplacement?.token == token {
        connectionReplacement?.pendingCacheValidity = PendingCacheValidity(
          customAdapterCommand: command.customAdapterCommand)
      }
      let prepared = try host.contextProvider.withConnectionContext {
        try prepareReplacement(host: host, command: command, request: request, token: token)
      }
      if connectionReplacement?.token == token {
        connectionReplacement?.server = prepared.server
      }
      do {
        let connection = try await HarnessACPConnection.start(
          prepared.options, events: makeACPEvents(token: token))
        if connectionReplacement?.token == token,
          let pending = connectionReplacement?.pendingCacheValidity
        {
          connection.cacheValidity = pending.validity
          connectionReplacement?.pendingCacheValidity?.connection = connection
        } else {
          connection.cacheValidity = .only([])
        }
        return EstablishedReplacement(connection: connection, prepared: prepared)
      } catch {
        prepared.server.close()
        throw error
      }
    }
    connectionReplacement = ConnectionReplacement(
      purpose: request.purpose, kind: request.targetKind, token: token, task: task)
    return task
  }

  private func prepareReplacement(
    host: HarnessSessionHost,
    command: HarnessAdapterCommand,
    request: ConnectionReplacementRequest,
    token: UInt64
  ) throws -> PreparedReplacement {
    let targetKind = request.targetKind
    let agentDef = try resolveAgentForConnect(host: host, resumed: true)
    let context = request.extractContext()
    let exposure = host.makeToolExposure(for: self, token: token)
    let server = try HarnessMCPServer(exposure: exposure, relayBinaryPath: host.relayBinaryPath)
    let basePrompt = host.contextProvider.composeSystemPrompt(
      kind: targetKind,
      session: .forSession(isRoot: isRoot, agent: agentDef, canSpawnAgent: canSpawnChildByDepth))
    let systemPrompt = Self.systemPrompt(basePrompt, handoffBlock: context?.promptBlock)
    let mcp = Self.resolveMCPServers(host: host, harnessServer: server, command: command)
    let approvalPolicy = host.approvalPolicy
    let options = HarnessACPStartOptions(
      kind: targetKind,
      command: command,
      cwd: host.cwd,
      addedEnvironment: host.originEnvironment,
      systemPrompt: systemPrompt,
      mcpServers: mcp.servers,
      initialModel: request.initialModel,
      initialModelMode: request.initialModelMode,
      effortRule: effortRule(request.effortScene, targetKind: targetKind),
      preferredApprovalModes: targetKind.preferredACPModes(for: approvalPolicy),
      fallbackApprovalModes: [],
      opening: request.opening,
      deliveryQueue: .main,
      timing: host.processTiming,
      processRecorder: host.processRecorder,
      installationGeneration: host.installationGeneration(for: targetKind)
    )
    return PreparedReplacement(
      kind: targetKind, token: token, server: server, options: options, context: context,
      approvalPolicy: approvalPolicy, approvalPolicyRevision: host.approvalPolicyRevision,
      excludedMCPServers: mcp.excluded, mcpConnectionNames: mcp.connectionNames)
  }

  static func systemPrompt(_ base: String, handoffBlock: String?) -> String {
    guard let handoffBlock else { return base }
    return base.isEmpty ? handoffBlock : base + "\n\n" + handoffBlock
  }

  func commitReplacement(
    _ newConn: HarnessACPConnection,
    replacing oldConn: HarnessACPConnection?,
    prepared: PreparedReplacement
  ) -> CommittedReplacement {
    let oldServer = mcpServer
    let oldKind = kind
    connectionToken = prepared.token
    if connectionReplacement?.purpose == .handoff { lastHandoffToken = prepared.token }
    kind = prepared.kind
    connection = newConn
    fallbackCycle.verifiedAgyQuota = nil
    mcpServer = prepared.server
    mcpConnectionNames = prepared.mcpConnectionNames
    agentSession.connect(newConn, isChild: !isRoot)
    requestedInitialModel = nil
    contextUsage = nil
    let choice = newConn.modelChoice()
    latestModelChoice = choice
    setDesiredEffort(newConn.info.desiredEffort)
    let modelFallback = applyInitialModel(newConn.info, choice: choice)
    appliedApprovalRevision = prepared.approvalPolicyRevision
    emitEffect(transcript.closeRunning())
    if let oldConn {
      beginBackgroundCloseConnection(oldConn, kind: oldKind, server: oldServer)
    } else {
      oldServer?.close()
      process = .ready
      initialAgentDefinition = nil
    }
    clearConnectionReplacement()
    let connected = HarnessConnectedEntry(
      resumed: false,
      acpAgent: newConn.info.name,
      version: newConn.info.version,
      agent: agent,
      agentSource: agentSource,
      systemPromptDelivery: newConn.info.systemPromptDelivery,
      tools: prepared.server.exposedToolNames,
      model: currentModel,
      excludedMCPServers: HarnessExcludedMCPServer.merged(
        prepared.excludedMCPServers, httpUnsupported: newConn.info.excludedHTTPMCPServers)
    )
    return CommittedReplacement(
      connected: connected,
      approvalFallback: Self.makeApprovalFallbackEntry(
        newConn.info.initialApprovalMode, policy: prepared.approvalPolicy),
      modelFallback: modelFallback,
      choice: choice
    )
  }

  func abandonReplacement(_ established: EstablishedReplacement) async {
    let prepared = established.prepared
    await closeConnection(established.connection, kind: prepared.kind, server: prepared.server)
    clearConnectionReplacement()
  }

  func replaceUnmaterializedHistory(with committed: CommittedReplacement) {
    transcript.resetForUnmaterializedHandoff()
    appendCommitted(.connected(committed.connected))
    appendFallbacks(of: committed)
  }

  func appendFallbacks(of committed: CommittedReplacement) {
    if let approvalFallback = committed.approvalFallback {
      appendCommitted(.approvalPolicy(approvalFallback))
    }
    if let modelFallback = committed.modelFallback {
      appendCommitted(.model(modelFallback))
    }
  }

  func cancelConnectionReplacement() {
    guard connectionReplacement != nil else { return }
    connectionReplacement?.isCancelledByInterrupt = true
    connectionReplacement?.task.cancel()
  }

  func clearConnectionReplacement() {
    connectionReplacement = nil
    guard !replacementSettleWaiters.isEmpty else { return }
    let waiters = replacementSettleWaiters
    replacementSettleWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  func waitForConnectionReplacementToSettle() async {
    while connectionReplacement != nil {
      await withCheckedContinuation { continuation in
        replacementSettleWaiters.append(continuation)
      }
    }
  }
}
