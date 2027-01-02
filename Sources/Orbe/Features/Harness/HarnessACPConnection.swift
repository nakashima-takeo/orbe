import Foundation

final class HarnessACPConnection: @unchecked Sendable {
  struct PendingRPC {
    let method: String
    let complete: (Result<HarnessJSONValue, Error>) -> Void
  }

  struct PendingPermission {
    let token: UInt64
    let toolCallId: String
    var task: Task<Void, Never>?
  }

  struct WaitingSteer {
    let text: String
    let onOutcome: (HarnessACPSteerOutcome) -> Void
  }

  let ioQueue: DispatchQueue
  let deliveryQueue: DispatchQueue
  let events: HarnessACPEvents
  let process: HarnessProcess
  let kind: HarnessAgentKind
  let cwd: String
  let adapterCommand: HarnessAdapterCommand
  let installationGeneration: UInt64
  let startedAt: ContinuousClock.Instant
  private(set) var info = HarnessACPConnectionInfo(
    name: "",
    version: "",
    systemPromptDelivery: .standard,
    initialModel: nil,
    initialApprovalMode: nil,
    approvalPolicyDowngrade: nil
  )
  private(set) var sessionId = ""
  private(set) var openingEffort: String?
  @MainActor var cacheValidity: HarnessCacheValidityScope = .all

  var nextRequestId: Int64 = 1
  var pendingRPC: [Int64: PendingRPC] = [:]
  var turnLedger = HarnessACPTurnLedger()
  var waitingSteer: WaitingSteer?
  var cancelledRequestIds: Set<Int64> = []
  var lastQuotaStatus: HarnessACPQuotaStatus?
  var initialRateLimits: [String: HarnessACPClaudeRateLimit]? = [:]
  var pendingPermissions: [HarnessJSONRPCID: PendingPermission] = [:]
  var nextPermissionToken: UInt64 = 1
  var configOptions: [HarnessACPConfigOption] = []
  var availableCommands: [HarnessACPAvailableCommand]?
  var turnContextPosition = HarnessTurnContextPosition()
  var lastKnownModeOption: HarnessACPConfigOption?
  var confirmedApprovalModeState: String?
  var exited = false
  var exitReason: HarnessACPExitReason?
  var established = false
  var closing = false

  private init(
    ioQueue: DispatchQueue,
    deliveryQueue: DispatchQueue,
    events: HarnessACPEvents,
    process: HarnessProcess,
    options: HarnessACPStartOptions,
    startedAt: ContinuousClock.Instant
  ) {
    self.ioQueue = ioQueue
    self.deliveryQueue = deliveryQueue
    self.events = events
    self.process = process
    self.kind = options.kind
    self.cwd = options.cwd
    self.adapterCommand = options.command
    self.installationGeneration = options.installationGeneration
    self.startedAt = startedAt
  }

  static func start(
    _ options: HarnessACPStartOptions,
    events: HarnessACPEvents
  ) async throws -> HarnessACPConnection {
    try Task.checkCancellation()
    let ioQueue = DispatchQueue(label: "dev.orbe.harness.acp.io")
    let delivery = options.deliveryQueue ?? DispatchQueue(label: "dev.orbe.harness.acp.delivery")
    let spec = HarnessProcess.LaunchSpec(
      executable: options.command.executable,
      arguments: options.command.arguments,
      cwd: options.cwd,
      environment: options.command.environment,
      timing: options.timing,
      isSuspended: options.processRecorder != nil,
      addedEnvironment: options.addedEnvironment.merging(
        options.processRecorder?.environment ?? [:]
      ) { $1 }
    )
    let startedAt = ContinuousClock.now
    let process = try HarnessProcess.launch(spec, queue: ioQueue)
    let conn = HarnessACPConnection(
      ioQueue: ioQueue,
      deliveryQueue: delivery,
      events: events,
      process: process,
      options: options,
      startedAt: startedAt
    )
    process.start(
      onLine: { [weak conn] line in conn?.handleLine(line) },
      onExit: { [weak conn] reason in conn?.handleProcessExit(reason) }
    )

    do {
      try await withTaskCancellationHandler {
        if let recorder = options.processRecorder {
          try await conn.resume(options.command.executable, recordedBy: recorder)
        }
        try await conn.performHandshake(options)
      } onCancel: {
        process.terminateSignalSync(cause: .requested)
      }
      return conn
    } catch {
      await conn.close()
      if Task.isCancelled, case HarnessACPError.processExited(let reason) = error,
        reason.cause == .requested
      {
        throw CancellationError()
      }
      throw error
    }
  }

  var hasExited: Bool {
    ioQueue.sync { exited }
  }

  func modelChoice() -> HarnessModelChoice? {
    Self.resolveModelChoice(from: latestConfigOptions)
  }

  var latestAvailableCommands: [HarnessACPAvailableCommand]? {
    ioQueue.sync { availableCommands }
  }

  nonisolated(nonsending) func prompt(_ text: String) async throws -> HarnessACPStopReason {
    ioQueue.sync { turnContextPosition = HarnessTurnContextPosition() }
    let result = try await sendRequest(
      method: "session/prompt", params: promptParams(text),
      onWrite: { [self] id in turnLedger.beginTurn(requestId: id) })
    return try HarnessACPDecode.stopReason(result)
  }

  func setModel(_ value: String) async throws -> String {
    guard let option = ioQueue.sync(execute: { Self.modelOption(from: configOptions) }) else {
      throw HarnessACPError.modelOptionUnavailable(requested: value)
    }
    let result = try await sendRequest(
      method: "session/set_config_option",
      params: [
        "sessionId": .string(sessionId),
        "configId": .string(option.id),
        "value": .string(value),
      ]
    )
    guard let rawOptions = result["configOptions"]?.arrayValue else {
      throw HarnessACPError.invalidResponse(
        method: "session/set_config_option",
        detail: "configOptions が配列ではありません"
      )
    }
    let decoded = HarnessACPDecode.configOptions(rawOptions)
    guard let actual = Self.modelOption(from: decoded)?.currentValue, !actual.isEmpty else {
      throw HarnessACPError.invalidResponse(
        method: "session/set_config_option", detail: "応答にモデルの現在値がありません。")
    }
    return actual
  }

  func cancel() {
    ioQueue.async { [self] in
      guard !closing, !exited else { return }
      sendNotification(method: "session/cancel", params: ["sessionId": .string(sessionId)])
      cancelSteering()
      for id in Array(pendingPermissions.keys) {
        cancelPermission(id: id, replyCancelled: true)
      }
    }
  }

  func terminateSignalSync() {
    process.terminateSignalSync(cause: .requested)
  }

  func close() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      ioQueue.async { [self] in
        closing = true
        for id in Array(pendingPermissions.keys) {
          cancelPermission(id: id, replyCancelled: false)
        }
        process.beginTerminate(cause: .requested)
        continuation.resume()
      }
    }
    await process.terminate(cause: .requested)
  }

  private func resume(
    _ executable: String, recordedBy recorder: HarnessProcessRecorder
  ) async throws {
    do {
      try process.startRecording(in: recorder.record(process.pid))
    } catch let error as POSIXError {
      throw HarnessACPError.spawnFailed(executable: executable, errno: error.code.rawValue)
    }
    try await recorder.save(process.pid)
    process.resume()
  }

  private func performHandshake(_ options: HarnessACPStartOptions) async throws {
    try Task.checkCancellation()
    let initRaw = try await sendRequest(
      method: "initialize",
      params: [
        "protocolVersion": .int(1),
        "clientInfo": .object(["name": .string("orbe"), "version": .string("0.1.0")]),
        "clientCapabilities": .object(["session": .object(["cursors": .object([:])])]),
      ]
    )
    let initResult = try HarnessACPDecode.initializeResult(
      initRaw,
      defaultName: options.kind.rawValue
    )
    let supportsHTTP = initResult.mcpCapabilities.http
    let excludedHTTP = supportsHTTP ? [] : options.mcpServers.filter(\.isHTTP).map(\.name)
    sessionId = try await openSession(
      options: options, delivery: initResult.systemPromptDelivery,
      mcpServers: options.mcpServers.filter { supportsHTTP || !$0.isHTTP })
    openingEffort = reportedConfig().effort?.value
    let initialModel: HarnessACPInitialModelOutcome?
    if let requested = options.initialModel {
      initialModel = try await applyInitialModel(
        requested: requested,
        mode: options.initialModelMode
      )
    } else {
      initialModel = nil
    }
    let desiredEffort = try await applyEffort(options.effortRule)
    let (initialApprovalMode, approvalPolicyDowngrade) = try await applyInitialApprovalMode(
      preferredModes: options.preferredApprovalModes,
      fallbacks: options.fallbackApprovalModes
    )
    info = HarnessACPConnectionInfo(
      name: initResult.agentName,
      version: initResult.agentVersion,
      systemPromptDelivery: initResult.systemPromptDelivery,
      initialModel: initialModel,
      initialApprovalMode: initialApprovalMode,
      approvalPolicyDowngrade: approvalPolicyDowngrade,
      desiredEffort: desiredEffort,
      supportsQuota: initResult.supportsQuota,
      steeringMethod: initResult.supportsSteeringRequest
        ? .steeringRequest : options.kind.undeclaredSteeringMethod,
      excludedHTTPMCPServers: excludedHTTP
    )
    try markEstablished(options.effortRule)
  }
}

extension HarnessACPConnection {
  private func applyInitialModel(
    requested: String,
    mode: HarnessACPInitialModelMode
  ) async throws -> HarnessACPInitialModelOutcome {
    let choice = modelChoice()
    if choice?.currentValue == requested {
      return .applied(requested: requested, actual: requested)
    }
    switch mode {
    case .required:
      let actual = try await setModel(requested)
      guard actual == requested else {
        throw HarnessACPError.invalidResponse(
          method: "session/set_config_option", detail: HarnessMessages.requiredModelMismatch)
      }
      return .applied(requested: requested, actual: actual)
    case .fallbackToCurrent:
      guard let choice else {
        return .fallback(requested: requested, actual: nil, reason: .optionUnavailable)
      }
      guard choice.options.contains(where: { $0.value == requested }) else {
        return .fallback(requested: requested, actual: choice.currentValue, reason: .notInOptions)
      }
      do {
        let actual = try await setModel(requested)
        return .applied(requested: requested, actual: actual)
      } catch let acpError as HarnessACPError {
        switch acpError {
        case .rpcError, .modelOptionUnavailable:
          let fallbackActual = modelChoice()?.currentValue ?? choice.currentValue
          let detail = acpError.errorDescription ?? String(describing: acpError)
          return .fallback(
            requested: requested,
            actual: fallbackActual,
            reason: .rejected(detail)
          )
        case .executableNotFound, .spawnFailed, .unsupportedProtocolVersion,
          .unsupportedCapability, .invalidResponse, .effortUnavailable, .approvalModeUnavailable,
          .processExited, .connectionClosed:
          throw acpError
        }
      }
    }
  }

  private func markEstablished(_ effortRule: HarnessEffortRule) throws {
    try ioQueue.sync {
      if exited, let reason = exitReason {
        throw HarnessACPError.processExited(reason)
      }
      if closing { throw HarnessACPError.connectionClosed }
      if Task.isCancelled { throw CancellationError() }
      try HarnessReportedConfig(configOptions).requireChoice(of: effortRule)
      established = true
    }
  }

  private static func modelOption(
    from options: [HarnessACPConfigOption]
  ) -> HarnessACPConfigOption? {
    options.first { $0.category == "model" }
  }

  static func resolveModelChoice(
    from options: [HarnessACPConfigOption]
  ) -> HarnessModelChoice? {
    guard let option = modelOption(from: options) else { return nil }
    return HarnessModelChoice(
      configId: option.id,
      currentValue: option.currentValue,
      options: option.options
    )
  }
}
