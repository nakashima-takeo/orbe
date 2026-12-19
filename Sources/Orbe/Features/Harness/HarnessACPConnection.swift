import Foundation

/// 外部 ACP v1 エージェント子プロセスへの NDJSON JSON-RPC 2.0 接続。
/// 内部 I/O と台帳操作は `ioQueue` に閉じ、利用者への全配送は `deliveryQueue` へ FIFO で積む。
final class HarnessACPConnection: @unchecked Sendable {
  struct PendingRPC {
    let method: String
    let continuation: CheckedContinuation<HarnessJSONValue, Error>
  }

  struct PendingPermission {
    let token: UInt64
    var task: Task<Void, Never>?
  }

  let ioQueue: DispatchQueue
  let deliveryQueue: DispatchQueue
  let events: HarnessACPEvents
  let process: HarnessProcess
  private(set) var info = HarnessACPConnectionInfo(
    name: "",
    version: "",
    systemPromptDelivery: .standard,
    initialModel: nil,
    initialApprovalMode: nil,
    approvalPolicyDowngrade: nil
  )
  private(set) var sessionId = ""

  var nextRequestId: Int64 = 1
  var pendingRPC: [Int64: PendingRPC] = [:]
  var cancelledRequestIds: Set<Int64> = []
  var lastQuotaStatus: HarnessACPQuotaStatus?
  var pendingPermissions: [HarnessJSONRPCID: PendingPermission] = [:]
  var nextPermissionToken: UInt64 = 1
  var configOptions: [HarnessACPConfigOption] = []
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
    process: HarnessProcess
  ) {
    self.ioQueue = ioQueue
    self.deliveryQueue = deliveryQueue
    self.events = events
    self.process = process
  }

  static func start(
    _ options: HarnessACPStartOptions,
    events: HarnessACPEvents
  ) async throws -> HarnessACPConnection {
    try Task.checkCancellation()
    let ioQueue = DispatchQueue(label: "dev.orbe.harness.acp.io")
    let delivery = options.deliveryQueue ?? DispatchQueue(label: "dev.orbe.harness.acp.delivery")
    let spec = HarnessProcess.LaunchSpec(
      executable: options.executable,
      arguments: options.arguments,
      cwd: options.cwd,
      environment: options.environment,
      timing: options.timing
    )
    let process = try HarnessProcess.launch(spec, queue: ioQueue)
    let conn = HarnessACPConnection(
      ioQueue: ioQueue,
      deliveryQueue: delivery,
      events: events,
      process: process
    )
    process.start(
      onLine: { [weak conn] line in conn?.handleLine(line) },
      onExit: { [weak conn] reason in conn?.handleProcessExit(reason) }
    )

    do {
      try await withTaskCancellationHandler {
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
    ioQueue.sync { Self.resolveModelChoice(from: configOptions) }
  }

  /// 呼び出し元の実行文脈のまま `session/prompt` の書き込みを予約する（後から呼んだ `cancel()` に追い越されない）。
  nonisolated(nonsending) func prompt(_ text: String) async throws -> HarnessACPStopReason {
    let result = try await sendRequest(
      method: "session/prompt",
      params: [
        "sessionId": .string(sessionId),
        "prompt": .array([.object(["type": .string("text"), "text": .string(text)])]),
      ]
    )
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
    return Self.modelOption(from: decoded)?.currentValue ?? value
  }

  func cancel() {
    ioQueue.async { [self] in
      guard !closing, !exited else { return }
      sendNotification(method: "session/cancel", params: ["sessionId": .string(sessionId)])
      for id in Array(pendingPermissions.keys) {
        cancelPermission(id: id, replyCancelled: true)
      }
    }
  }

  /// `process.queue === ioQueue` のため、二重 `sync` を避けて `process` へ直接委譲する。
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

  private func performHandshake(_ options: HarnessACPStartOptions) async throws {
    try Task.checkCancellation()
    let initRaw = try await sendRequest(
      method: "initialize",
      params: [
        "protocolVersion": .int(1),
        "clientInfo": .object(["name": .string("orbe"), "version": .string("0.1.0")]),
        "clientCapabilities": .object([:]),
      ]
    )
    let initResult = try HarnessACPDecode.initializeResult(
      initRaw,
      defaultName: options.kind.rawValue
    )
    sessionId = try await openSession(options: options, delivery: initResult.systemPromptDelivery)
    let initialModel: HarnessACPInitialModelOutcome?
    if let requested = options.initialModel {
      initialModel = try await applyInitialModel(
        requested: requested,
        mode: options.initialModelMode
      )
    } else {
      initialModel = nil
    }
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
      supportsQuota: initResult.supportsQuota
    )
    try markEstablished()
  }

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
          .unsupportedCapability, .invalidResponse, .approvalModeUnavailable,
          .processExited, .connectionClosed:
          throw acpError
        }
      }
    }
  }

  private func openSession(
    options: HarnessACPStartOptions,
    delivery: HarnessSystemPromptDelivery
  ) async throws -> String {
    var params = Self.buildSessionParams(options: options, delivery: delivery)
    if let resumeId = options.resumeSessionId {
      params["sessionId"] = .string(resumeId)
      let raw = try await sendRequest(method: "session/resume", params: params)
      guard raw.objectValue != nil else {
        throw HarnessACPError.invalidResponse(method: "session/resume", detail: "オブジェクトではありません")
      }
      return resumeId
    }
    let raw = try await sendRequest(method: "session/new", params: params)
    guard let newId = raw["sessionId"]?.stringValue, !newId.isEmpty else {
      throw HarnessACPError.invalidResponse(method: "session/new", detail: "sessionId がありません")
    }
    return newId
  }

  private func markEstablished() throws {
    try ioQueue.sync {
      if exited, let reason = exitReason {
        throw HarnessACPError.processExited(reason)
      }
      if closing { throw HarnessACPError.connectionClosed }
      if Task.isCancelled { throw CancellationError() }
      established = true
    }
  }

  private static func buildSessionParams(
    options: HarnessACPStartOptions,
    delivery: HarnessSystemPromptDelivery
  ) -> [String: HarnessJSONValue] {
    var params: [String: HarnessJSONValue] = [
      "cwd": .string(options.cwd),
      "mcpServers": .array(options.mcpServers.map(\.jsonValue)),
    ]
    var meta = options.kind.sessionMeta
    if !options.systemPrompt.isEmpty {
      switch delivery {
      case .standard:
        params["systemPrompt"] = .object([
          "mode": .string("append"),
          "content": .array([
            .object(["type": .string("text"), "text": .string(options.systemPrompt)])
          ]),
        ])
      case .antigravityMeta:
        meta["antigravity"] = .object([
          "systemPrompt": .object(["append": .string(options.systemPrompt)])
        ])
      }
    }
    if !meta.isEmpty { params["_meta"] = .object(meta) }
    return params
  }

  private static func modelOption(
    from options: [HarnessACPConfigOption]
  ) -> HarnessACPConfigOption? {
    options.first { $0.category == "model" }
  }

  private static func resolveModelChoice(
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
