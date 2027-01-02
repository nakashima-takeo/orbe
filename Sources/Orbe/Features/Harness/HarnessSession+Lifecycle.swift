import Foundation

extension HarnessSession {
  func open() async throws {
    try Task.checkCancellation()
    guard !stopped, host?.isClosing == false else {
      throw HarnessHubError.hubClosed
    }
    if process == .ready { return }
    try await withTaskCancellationHandler {
      try await awaitOpenContinuation()
    } onCancel: {
      Task { @MainActor [weak self] in
        self?.handleOpenCancellation()
      }
    }
  }

  private func awaitOpenContinuation() async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      if Task.isCancelled {
        cont.resume(throwing: CancellationError())
        return
      }
      if stopped || host?.isClosing != false {
        cont.resume(throwing: HarnessHubError.hubClosed)
        return
      }
      openContinuation = cont
      opening = true
      reconcile()
    }
  }

  private func handleOpenCancellation() {
    guard openContinuation != nil else { return }
    openCancelled = true
    if let task = connectTask {
      task.cancel()
      return
    }
    if process == .none {
      failOpen(CancellationError())
      host?.onSessionStateChanged(self)
    }
  }

  func failOpen(_ error: Error) {
    opening = false
    openCancelled = false
    guard let continuation = openContinuation else { return }
    openContinuation = nil
    continuation.resume(throwing: error)
  }

  private func succeedOpen() {
    opening = false
    openCancelled = false
    guard let continuation = openContinuation else { return }
    openContinuation = nil
    continuation.resume()
  }

  struct PreparedConnection {
    let server: HarnessMCPServer
    let options: HarnessACPStartOptions
    let approvalPolicy: HarnessApprovalPolicy
    let approvalPolicyRevision: UInt64
    let excludedMCPServers: [HarnessExcludedMCPServer]
    let mcpConnectionNames: HarnessMCPConnectionNames
  }

  struct EstablishedConnection {
    let connection: HarnessACPConnection
    let prepared: PreparedConnection
  }

  func connectConnection() async {
    guard let host, !stopped, !host.isClosing else {
      failOpen(HarnessHubError.hubClosed)
      return
    }
    if openCancelled {
      failOpen(CancellationError())
      return
    }
    if isRoot, !opening { return }
    let resumed = agentSessionId != nil
    activeConnectCount += 1
    defer { activeConnectCount -= 1 }
    let task = beginConnectTask(host: host, resumed: resumed)
    let token = connectionToken
    defer { clearPendingConnect(token: token) }

    do {
      let established = try await task.value
      if connectTask == task { connectTask = nil }
      guard !stopped, !host.isClosing, !openCancelled, connectionToken == token else {
        let abortError: Error = openCancelled ? CancellationError() : HarnessHubError.hubClosed
        await abortEstablishedConnection(
          established.connection,
          server: established.prepared.server,
          token: token,
          error: abortError
        )
        return
      }
      completeConnection(
        established.connection, prepared: established.prepared, resumed: resumed, host: host)
    } catch {
      if connectTask == task { connectTask = nil }
      handleConnectFailure(error, token: token)
    }
  }

  func beginConnectTask(
    host: HarnessSessionHost,
    resumed: Bool,
    modelOverride: String? = nil
  ) -> Task<EstablishedConnection, Error> {
    advanceConnectionToken()
    let token = connectionToken
    pendingConnect = nil
    process = .connecting
    let target = recoveryWait?.agyResumeTarget ?? (resumed ? agyResumeTarget : nil)
    let task = Task {
      let command = try await Self.launchCommand(of: kind, host: host)
      if let target,
        target.sessionId != agentSessionId || !command.hasSameTarget(as: target.command)
      {
        throw HarnessHubError.agentUnavailable(HarnessMessages.autoFallbackSwitchFailedReason)
      }
      if connectionToken == token {
        pendingConnect = PendingConnect(
          token: token, kind: kind,
          cacheValidity: PendingCacheValidity(customAdapterCommand: command.customAdapterCommand))
      }
      let prepared = try host.contextProvider.withConnectionContext {
        try prepareConnection(
          host: host, command: command, resumed: resumed, token: token,
          modelOverride: modelOverride)
      }
      mcpServer = prepared.server
      do {
        let connection = try await HarnessACPConnection.start(
          prepared.options, events: makeACPEvents(token: token))
        applyPendingConnectValidity(to: connection, token: token)
        return EstablishedConnection(connection: connection, prepared: prepared)
      } catch {
        prepared.server.close()
        if mcpServer === prepared.server { mcpServer = nil }
        clearPendingConnect(token: token)
        throw error
      }
    }
    connectTask = task
    host.onSessionStateChanged(self)
    return task
  }

  private func prepareConnection(
    host: HarnessSessionHost,
    command: HarnessAdapterCommand,
    resumed: Bool,
    token: UInt64,
    modelOverride: String?
  ) throws -> PreparedConnection {
    let agentDef = try resolveAgentForConnect(host: host, resumed: resumed)
    let exposure = host.makeToolExposure(for: self, token: token)
    let server = try HarnessMCPServer(
      exposure: exposure,
      relayBinaryPath: host.relayBinaryPath
    )
    let basePrompt = host.contextProvider.composeSystemPrompt(
      kind: kind,
      session: .forSession(isRoot: isRoot, agent: agentDef, canSpawnAgent: canSpawnChildByDepth))
    let systemPrompt = Self.systemPrompt(
      basePrompt, handoffBlock: resumed ? nil : host.lastHandoffBlock(for: self))
    let mcp = Self.resolveMCPServers(host: host, harnessServer: server, command: command)
    let initialModel = modelOverride ?? (resumed ? currentModel : requestedInitialModel)
    let initialModelMode: HarnessACPInitialModelMode =
      modelOverride != nil ? .required : (resumed ? resumedModelMode : requestedInitialModelMode)
    let approvalPolicy = host.approvalPolicy
    let approvalPolicyRevision = host.approvalPolicyRevision
    let fallbackApprovalModes: [HarnessACPApprovalModeFallback] =
      (resumed && isRoot)
      ? approvalPolicy.saferFallbackPolicies.map {
        HarnessACPApprovalModeFallback(policy: $0, preferredModes: kind.preferredACPModes(for: $0))
      }
      : []
    let options = HarnessACPStartOptions(
      kind: kind,
      command: command,
      cwd: host.cwd,
      addedEnvironment: host.originEnvironment,
      systemPrompt: systemPrompt,
      mcpServers: mcp.servers,
      initialModel: initialModel,
      initialModelMode: initialModelMode,
      effortRule: effortRule(
        resumed
          ? .reconnect(model: currentModel, effort: desiredEffort) : .newSession(initialEffort)),
      preferredApprovalModes: kind.preferredACPModes(for: approvalPolicy),
      fallbackApprovalModes: fallbackApprovalModes,
      opening: agentSessionId.map {
        transcript.committed.opening(ofSaved: $0, kind: kind)
      } ?? .new,
      deliveryQueue: .main,
      timing: host.processTiming,
      processRecorder: host.processRecorder,
      installationGeneration: host.installationGeneration(for: kind)
    )
    return PreparedConnection(
      server: server, options: options,
      approvalPolicy: approvalPolicy, approvalPolicyRevision: approvalPolicyRevision,
      excludedMCPServers: mcp.excluded, mcpConnectionNames: mcp.connectionNames
    )
  }

  static func resolveMCPServers(
    host: HarnessSessionHost,
    harnessServer: HarnessMCPServer,
    command: HarnessAdapterCommand
  ) -> HarnessResolvedMCPServers {
    let control = HarnessControlMCPServer.spec(
      bridgeBinaryPath: harnessServer.bridgeBinaryPath, originEnvironment: host.originEnvironment)
    let external = host.contextProvider.resolveMCPServers(
      searchPATH: command.environment?["PATH"])
    return HarnessResolvedMCPServers(
      servers: [harnessServer.mcpServerSpec] + [control].compactMap { $0 } + external.servers,
      excluded: external.excluded, connectionNames: external.connectionNames)
  }

  func resolveAgentForConnect(
    host: HarnessSessionHost,
    resumed: Bool
  ) throws -> HarnessAgentDefinition? {
    guard let identity = agentIdentity else { return nil }
    if !resumed, let snapshot = initialAgentDefinition {
      return snapshot
    }
    switch host.contextProvider.resolveAgentForResume(identity) {
    case .available(let definition) where definition.identity == identity:
      return definition
    case .available:
      throw HarnessHubError.agentUnavailable(
        "エージェント「\(identity.name)」（\(identity.source.rawValue)）の所属層または名称が一致しません。"
      )
    case .unavailable(let reason):
      throw HarnessHubError.agentUnavailable(reason)
    }
  }

  func abortEstablishedConnection(
    _ conn: HarnessACPConnection,
    server: HarnessMCPServer,
    token: UInt64,
    error: Error
  ) async {
    var closingToken: UInt64?
    if connectionToken == token {
      advanceConnectionToken()
      closingToken = connectionToken
      process = .closing
    }
    if mcpServer === server { mcpServer = nil }
    await closeConnection(conn, kind: kind, server: server)
    guard let closingToken, connectionToken == closingToken else { return }
    process = .none
    failOpen(error)
  }

  func completeConnection(
    _ conn: HarnessACPConnection,
    prepared: PreparedConnection,
    resumed: Bool,
    host: HarnessSessionHost
  ) {
    initialAgentDefinition = nil
    connection = conn
    pendingConnect = nil
    mcpConnectionNames = prepared.mcpConnectionNames
    agentSession.connect(conn, isChild: !isRoot)
    let choice = conn.modelChoice()
    latestModelChoice = choice
    setDesiredEffort(conn.info.desiredEffort)
    let fallbackEntry = applyInitialModel(
      conn.info, choice: choice, fallback: currentModel ?? requestedInitialModel)
    let approvalFallbackEntry: HarnessApprovalPolicyEntry?
    if let downgrade = conn.info.approvalPolicyDowngrade {
      host.onRootApprovalPolicyDowngraded(to: downgrade.policy)
      appliedApprovalRevision = host.approvalPolicyRevision
      approvalFallbackEntry = Self.makeApprovalPolicyDowngradeEntry(
        downgrade, from: prepared.approvalPolicy)
    } else {
      appliedApprovalRevision = prepared.approvalPolicyRevision
      approvalFallbackEntry = Self.makeApprovalFallbackEntry(
        conn.info.initialApprovalMode, policy: prepared.approvalPolicy)
    }
    process = .ready
    opening = false

    let connectedEntry = HarnessConnectedEntry(
      resumed: resumed,
      acpAgent: conn.info.name,
      version: conn.info.version,
      agent: agent,
      agentSource: agentSource,
      systemPromptDelivery: conn.info.systemPromptDelivery,
      tools: prepared.server.exposedToolNames,
      model: currentModel,
      excludedMCPServers: HarnessExcludedMCPServer.merged(
        prepared.excludedMCPServers, httpUnsupported: conn.info.excludedHTTPMCPServers)
    )
    appendCommitted(.connected(connectedEntry))
    if let approvalFallbackEntry {
      appendCommitted(.approvalPolicy(approvalFallbackEntry))
    }
    if let fallbackEntry {
      appendCommitted(.model(fallbackEntry))
    }
    host.onSessionConnected(self, modelChoice: choice)
    publishConnectedQuota(conn, host: host)
    if !isRoot, !resumed {
      host.emitHook(.sessionStart(resumed: false), for: self)
    }
    succeedOpen()
    host.onSessionStateChanged(self)
  }

  func applyInitialModel(
    _ info: HarnessACPConnectionInfo, choice: HarnessModelChoice?, fallback: String? = nil
  ) -> HarnessModelEntry? {
    currentModel = info.effectiveModel(choice: choice, fallback: fallback)
    guard case .fallback(let requested, let actual, let reason) = info.initialModel else {
      return nil
    }
    return HarnessModelEntry(
      result: .fallback, requested: requested, current: actual, options: choice?.options ?? [],
      error: Self.formatFallbackReason(requested: requested, actual: actual, reason: reason))
  }

  static func formatFallbackReason(
    requested: String,
    actual: String?,
    reason: HarnessACPInitialModelFallbackReason
  ) -> String {
    let target = actual.map { "「\($0)」" } ?? "既定モデル"
    switch reason {
    case .optionUnavailable:
      return "モデル設定項目が存在しないため、モデル「\(requested)」を適用できず\(target)へフォールバックしました。"
    case .notInOptions:
      return "モデル「\(requested)」は現在の選択肢に存在しないため、\(target)へフォールバックしました。"
    case .rejected(let detail):
      return "モデル「\(requested)」の適用が拒否されたため、\(target)へフォールバックしました（\(detail)）。"
    }
  }

  private func handleConnectFailure(_ error: Error, token: UInt64) {
    guard connectionToken == token else { return }
    process = .none
    let failureError: Error = openCancelled ? CancellationError() : error
    if openContinuation != nil {
      failOpen(failureError)
      host?.onSessionStateChanged(self)
      return
    }
    opening = false
    guard let host, !stopped, !host.isClosing else { return }
    if agentSessionId == nil {
      hasFailedInitialConnect = true
    }
    let hadStarting = hasStartingInbox
    if agentSessionId == nil {
      inbox.removeAll()
    } else {
      _ = scrubInboxForSubtreeQuiesce()
    }
    if !isRoot, hadStarting {
      host.onChildConnectFailed(self, reason: Self.describeError(error))
    }
    host.onSessionStateChanged(self)
  }

  static func describeError(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? String(describing: error)
  }
}
