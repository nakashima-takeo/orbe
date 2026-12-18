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

  func reconcile() {
    guard pumpTask == nil, needsPumpStep() else { return }
    pumpTask = Task { @MainActor [weak self] in
      await self?.runPump()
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

  private func needsPumpStep() -> Bool {
    if process == .ready, stopped || (connection?.hasExited ?? true) { return true }
    if stopped { return false }
    let switchingApproval = host?.isApprovalPolicySwitching ?? false
    if process == .none, opening || (!isRoot && hasStartingInbox) { return true }
    if process == .ready, !isModelSwitching, !isHandoffInProgress, !switchingApproval,
      hasStartingInbox
    {
      return true
    }
    if process == .ready, !isRoot, !switchingApproval, waits.isEmpty { return true }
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
      let switchingApproval = host?.isApprovalPolicySwitching ?? false
      if process == .none, opening || (!isRoot && hasStartingInbox) {
        await connectConnection()
        continue
      }
      if process == .ready, !isModelSwitching, !isHandoffInProgress, !switchingApproval,
        hasStartingInbox
      {
        guard await syncApprovalPolicyBeforeTurnIfNeeded() else { continue }
        await runTurn()
        continue
      }
      if process == .ready, !isRoot, !switchingApproval, waits.isEmpty {
        await releaseConnection(exited: false)
        continue
      }
      return
    }
  }

  private struct PreparedConnection {
    let role: HarnessRoleDefinition?
    let server: HarnessMCPServer
    let options: HarnessACPStartOptions
    let approvalPolicy: HarnessApprovalPolicy
    let approvalPolicyRevision: UInt64
  }

  private func connectConnection() async {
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
    advanceConnectionToken()
    let token = connectionToken
    let prepared: PreparedConnection
    do {
      prepared = try host.contextProvider.withConnectionContext {
        try prepareConnection(host: host, resumed: resumed, token: token)
      }
    } catch {
      handleConnectFailure(error, server: nil, token: token)
      return
    }

    process = .connecting
    mcpServer = prepared.server
    activeConnectCount += 1
    defer { activeConnectCount -= 1 }
    host.onSessionStateChanged(self)

    let events = makeACPEvents(token: token)
    let task = Task { try await HarnessACPConnection.start(prepared.options, events: events) }
    connectTask = task

    do {
      let conn = try await task.value
      if connectTask == task { connectTask = nil }
      guard !stopped, !host.isClosing, !openCancelled, connectionToken == token else {
        let abortError: Error = openCancelled ? CancellationError() : HarnessHubError.hubClosed
        await abortEstablishedConnection(
          conn,
          server: prepared.server,
          token: token,
          error: abortError
        )
        return
      }
      completeConnection(conn, prepared: prepared, resumed: resumed, host: host)
    } catch {
      if connectTask == task { connectTask = nil }
      handleConnectFailure(error, server: prepared.server, token: token)
    }
  }

  private func prepareConnection(
    host: HarnessSessionHost,
    resumed: Bool,
    token: UInt64
  ) throws -> PreparedConnection {
    let roleDef = try resolveRoleForConnect(host: host, resumed: resumed)
    let command = try host.adapterLauncher(kind)
    let exposure = host.makeToolExposure(for: self, role: roleDef, token: token)
    let server = try HarnessMCPServer(
      exposure: exposure,
      relayBinaryPath: host.relayBinaryPath
    )
    let systemPrompt = host.contextProvider.composeSystemPrompt(kind: kind, role: roleDef)
    let initialModel = resumed ? currentModel : requestedInitialModel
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
      executable: command.executable,
      arguments: command.arguments,
      cwd: host.cwd,
      environment: command.environment,
      systemPrompt: systemPrompt,
      mcpServers: [server.mcpServerSpec],
      initialModel: initialModel,
      initialModelMode: resumed ? .fallbackToCurrent : requestedInitialModelMode,
      preferredApprovalModes: kind.preferredACPModes(for: approvalPolicy),
      fallbackApprovalModes: fallbackApprovalModes,
      resumeSessionId: agentSessionId,
      deliveryQueue: .main,
      timing: host.processTiming
    )
    return PreparedConnection(
      role: roleDef, server: server, options: options,
      approvalPolicy: approvalPolicy, approvalPolicyRevision: approvalPolicyRevision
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
    case .available(let definition) where definition.identity == identity:
      return definition
    case .available:
      throw HarnessHubError.roleUnavailable(
        "役割「\(identity.name)」（\(identity.source.rawValue)）の所属層または名称が一致しません。"
      )
    case .unavailable(let reason):
      throw HarnessHubError.roleUnavailable(reason)
    }
  }

  private func abortEstablishedConnection(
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
    let fallbackEntry = resolveInitialModelOutcome(conn.info.initialModel, choice: choice)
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
      agent: conn.info.name,
      version: conn.info.version,
      role: role,
      roleSource: roleSource,
      systemPromptDelivery: conn.info.systemPromptDelivery,
      tools: prepared.server.exposedToolNames,
      allowedSkills: prepared.role?.allowedSkills,
      allowedRoles: prepared.role?.allowedRoles,
      model: currentModel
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
    succeedOpen()
    host.onSessionStateChanged(self)
  }

  private func resolveInitialModelOutcome(
    _ outcome: HarnessACPInitialModelOutcome?,
    choice: HarnessModelChoice?
  ) -> HarnessModelEntry? {
    switch outcome {
    case .applied(_, let actual):
      currentModel = actual
      return nil
    case .fallback(let requested, let actual, let reason):
      currentModel = actual
      let message = Self.formatFallbackReason(requested: requested, actual: actual, reason: reason)
      return HarnessModelEntry(
        result: .fallback,
        requested: requested,
        current: actual,
        options: choice?.options ?? [],
        error: message
      )
    case nil:
      currentModel = choice?.currentValue ?? currentModel ?? requestedInitialModel
      return nil
    }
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

  private func handleConnectFailure(
    _ error: Error,
    server: HarnessMCPServer?,
    token: UInt64
  ) {
    server?.close()
    if let server, mcpServer === server { mcpServer = nil }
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
