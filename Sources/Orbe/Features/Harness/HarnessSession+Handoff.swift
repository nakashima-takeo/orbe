import Foundation

/// 親・子共通の別 CLI への世代交代（make-before-break）を担うセッション側の操作。
/// 新接続は予約トークンで起動し、確定までは旧接続のトークンを有効なまま据え置く（休止中の子は旧接続なし）。
extension HarnessSession {
  /// 回収中の接続と、その接続が使う CLI。
  struct ClosingConnection {
    let connection: HarnessACPConnection
    let kind: HarnessAgentKind
  }

  /// セッション内ハンドオフで起動中の新 CLI 接続。起動コマンドの解決を始める前に登録する。
  struct InFlightHandoff {
    let kind: HarnessAgentKind
    let token: UInt64
    let task: Task<EstablishedHandoff, Error>
    /// 起動コマンドが決まった後に作る。
    var server: HarnessMCPServer?
    var cancelledByInterrupt = false
  }

  struct HandoffRequest {
    let targetKind: HarnessAgentKind
    let initialModel: String?
    let initialModelMode: HarnessACPInitialModelMode
    /// 引き継ぐ文脈の抽出。導入の完了を待つ間に進んだ作業も渡せるよう、起動コマンドが決まった後に呼ぶ。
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
    /// 接続準備時に送信対象から外した外部 MCP サーバー。
    let excludedMCPServers: [HarnessExcludedMCPServer]
  }

  struct EstablishedHandoff {
    let connection: HarnessACPConnection
    let prepared: PreparedHandoff
  }

  /// ハンドオフ確定で新しい CLI の正本へ積む記録。
  struct CommittedHandoff {
    let connected: HarnessConnectedEntry
    let approvalFallback: HarnessApprovalPolicyEntry?
    let modelFallback: HarnessModelEntry?
    let choice: HarnessModelChoice?
  }

  /// 主接続（`kind` の CLI）が起動中・稼働中か。
  var isPrimaryConnectionInUse: Bool {
    process != .none || opening || connection != nil || connectTask != nil
      || activeConnectCount > 0
  }

  var isHandoffInProgress: Bool { inFlightHandoff != nil }

  /// 主接続・起動中のハンドオフ接続・回収中接続のいずれかが指定 CLI のアダプタを使っているか。
  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    (self.kind == kind && isPrimaryConnectionInUse)
      || inFlightHandoff?.kind == kind
      || closingConnections.contains { $0.kind == kind }
  }

  /// 接続世代トークンを予約する。予約しただけでは `connectionToken` は変わらない。
  func allocateConnectionToken() -> UInt64 {
    lastAllocatedConnectionToken &+= 1
    return lastAllocatedConnectionToken
  }

  /// 新しいトークンを予約して有効化し、それまでの接続のイベント・ツール呼び出しを無効にする。
  func advanceConnectionToken() {
    connectionToken = allocateConnectionToken()
    cancelPendingTurnWork()
  }

  /// 新 CLI の起動コマンドの解決から接続の確立までを行うタスクを始め、`await` を挟まず `inFlightHandoff` へ登録する。
  func beginHandoffConnection(
    host: HarnessSessionHost,
    request: HandoffRequest
  ) -> Task<EstablishedHandoff, Error> {
    let token = allocateConnectionToken()
    let task = Task {
      let command = try await host.adapterLauncher(request.targetKind)
      try Task.checkCancellation()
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

  /// 主接続を新接続へ同一ターン内で差し替え、旧世代のモデル・選択肢・進行中表示を掃き出して旧接続を裏で切断する。
  /// 休止中の子（旧接続なし）は新接続で稼働状態へ移る。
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

  /// 確定しなかった新接続を回収してから進行中ハンドオフを解く（旧接続・履歴には触れない）。
  func abandonHandoff(_ established: EstablishedHandoff) async {
    let prepared = established.prepared
    await closeConnection(established.connection, kind: prepared.kind, server: prepared.server)
    clearInFlightHandoff()
  }

  /// 未永続化の空会話で、旧親の初期接続記録を新親の非再開 `.connected`（＋新親側のフォールバック）へ置き換える。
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

  /// 中断操作で新 CLI の起動だけを止める（元の CLI の接続は無傷のまま残る）。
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

  /// 新しい CLI のモデルを新接続の応答だけから確定する（元の CLI のモデルへは戻らない）。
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
