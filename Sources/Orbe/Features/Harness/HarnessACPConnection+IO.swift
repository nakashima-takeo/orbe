import Foundation

extension HarnessACPConnection {
  var currentExitReason: HarnessACPExitReason? {
    ioQueue.sync { exitReason }
  }

  nonisolated(nonsending) func sendRequest(
    method: String,
    params: [String: HarnessJSONValue],
    onWrite: ((Int64) -> Void)? = nil
  ) async throws -> HarnessJSONValue {
    try await withCheckedThrowingContinuation { continuation in
      ioQueue.async { [self] in
        writeRequest(method: method, params: params, onWrite: onWrite) {
          continuation.resume(with: $0)
        }
      }
    }
  }

  func sendCancellableRequest(
    method: String,
    params: [String: HarnessJSONValue]
  ) async throws -> HarnessJSONValue {
    let reqId = ioQueue.sync { takeRequestId() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        ioQueue.async { [self] in
          if cancelledRequestIds.remove(reqId) != nil {
            deliveryQueue.async { continuation.resume(throwing: CancellationError()) }
            return
          }
          writeRequest(id: reqId, method: method, params: params) { continuation.resume(with: $0) }
        }
      }
    } onCancel: {
      ioQueue.async { [self] in
        if let pending = pendingRPC.removeValue(forKey: reqId) {
          completeRPC(pending, with: .failure(CancellationError()))
        } else if !exited {
          cancelledRequestIds.insert(reqId)
        }
      }
    }
  }

  private func takeRequestId() -> Int64 {
    defer { nextRequestId += 1 }
    return nextRequestId
  }

  func writeRequest(
    id reservedId: Int64? = nil,
    method: String,
    params: [String: HarnessJSONValue],
    onWrite: ((Int64) -> Void)? = nil,
    completion: @escaping (Result<HarnessJSONValue, Error>) -> Void
  ) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    let pending = PendingRPC(method: method, complete: completion)
    if exited, let reason = exitReason {
      completeRPC(pending, with: .failure(HarnessACPError.processExited(reason)))
      return
    }
    if closing {
      completeRPC(pending, with: .failure(HarnessACPError.connectionClosed))
      return
    }
    let id = reservedId ?? takeRequestId()
    let payload = HarnessJSONValue.object([
      "jsonrpc": .string("2.0"),
      "id": .int(id),
      "method": .string(method),
      "params": .object(params),
    ])
    guard let data = payload.encodeNDJSON() else {
      let err = HarnessACPError.invalidResponse(method: method, detail: "要求の符号化に失敗しました")
      completeRPC(pending, with: .failure(err))
      return
    }
    pendingRPC[id] = pending
    onWrite?(id)
    _ = process.write(data)
  }

  func sendNotification(method: String, params: [String: HarnessJSONValue]) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    let payload = HarnessJSONValue.object([
      "jsonrpc": .string("2.0"),
      "method": .string(method),
      "params": .object(params),
    ])
    guard let data = payload.encodeNDJSON() else { return }
    _ = process.write(data)
  }

  func sendResult(id: HarnessJSONValue, result: HarnessJSONValue) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    let payload = HarnessJSONValue.object([
      "jsonrpc": .string("2.0"),
      "id": id,
      "result": result,
    ])
    guard let data = payload.encodeNDJSON() else { return }
    _ = process.write(data)
  }

  func sendError(id: HarnessJSONValue, code: Int64, message: String) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    let payload = HarnessJSONValue.object([
      "jsonrpc": .string("2.0"),
      "id": id,
      "error": .object([
        "code": .int(code),
        "message": .string(message),
      ]),
    ])
    guard let data = payload.encodeNDJSON() else { return }
    _ = process.write(data)
  }

  func completeRPC(_ pending: PendingRPC, with result: Result<HarnessJSONValue, Error>) {
    deliveryQueue.async { pending.complete(result) }
  }

  func handleLine(_ line: Data) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) { return }
    guard let value = HarnessJSONValue.parse(line: line) else {
      sendError(id: .null, code: -32700, message: "parse error")
      return
    }
    guard case .object(let obj) = value else {
      sendError(id: .null, code: -32600, message: "invalid request")
      return
    }
    handleMessageObject(obj)
  }

  private func handleMessageObject(_ obj: [String: HarnessJSONValue]) {
    if let rawMethod = obj["method"] {
      guard let method = rawMethod.stringValue else {
        sendError(id: obj["id"] ?? .null, code: -32600, message: "invalid request")
        return
      }
      if let rawId = obj["id"] {
        handleIncomingRequest(id: rawId, method: method, params: obj["params"])
      } else {
        handleIncomingNotification(method: method, params: obj["params"])
      }
      return
    }
    guard let rawId = obj["id"] else {
      sendError(id: .null, code: -32600, message: "invalid request")
      return
    }
    handleIncomingResponse(id: rawId, object: obj)
  }

  private func handleIncomingRequest(
    id: HarnessJSONValue,
    method: String,
    params: HarnessJSONValue?
  ) {
    switch method {
    case "session/request_permission":
      guard !closing, !exited else { return }
      guard let rpcId = HarnessJSONRPCID(id),
        let request = HarnessACPDecode.permissionRequest(params)
      else {
        sendError(id: id, code: -32602, message: "invalid params")
        return
      }
      guard established else {
        sendResult(id: rpcId.jsonValue, result: HarnessACPPermissionOutcome.cancelled.jsonValue)
        return
      }
      enqueuePermissionRequest(id: rpcId, request: request)
    default:
      sendError(id: id, code: -32601, message: "method not found: \(method)")
    }
  }

  private func handleIncomingNotification(method: String, params: HarnessJSONValue?) {
    switch method {
    case "session/update":
      guard !closing, !exited else { return }
      trackContextPosition(params)
      guard let update = HarnessACPDecode.sessionUpdate(params) else { return }
      switch update {
      case .configOptionUpdate(let options):
        configOptions = options
        updateModeObservation(from: options)
      case .availableCommandsUpdate(let commands):
        availableCommands = commands
      case .usageUpdate(let usage):
        if let limit = usage.claudeRateLimit, let type = limit.rateLimitType {
          initialRateLimits?[type] = limit
        }
      case .toolCallUpdate(let update):
        turnLedger.resumeToolCall(id: update.toolCallId)
        advanceWaitingSteer()
      case .agentMessageChunk, .agentThoughtChunk, .toolCall:
        break
      }
      guard established else { return }
      let handler = events.onUpdate
      deliveryQueue.async { handler(update) }
    case "quota/status_update":
      guard !closing, !exited, let status = HarnessACPDecode.quotaStatus(params) else { return }
      lastQuotaStatus = status
      initialRateLimits?.removeAll()
      guard established else { return }
      let handler = events.onQuotaStatusUpdate
      deliveryQueue.async { handler(status) }
    case "$/cancel_request":
      guard let rpcId = HarnessJSONRPCID(params?["requestId"]) else { return }
      cancelPermission(id: rpcId, replyCancelled: true)
    default:
      break
    }
  }

  private func trackContextPosition(_ params: HarnessJSONValue?) {
    guard established, params?["sessionId"]?.stringValue == sessionId,
      let update = params?["update"]?.objectValue
    else { return }
    turnContextPosition.follow(update, from: kind)
  }

  private func handleIncomingResponse(id: HarnessJSONValue, object: [String: HarnessJSONValue]) {
    guard case .int(let reqId) = id,
      let pending = pendingRPC.removeValue(forKey: reqId)
    else {
      return
    }
    let result: Result<HarnessJSONValue, Error>
    if let err = object["error"]?.objectValue {
      let code = err["code"]?.intValue ?? -32603
      let message = err["message"]?.stringValue ?? "unknown error"
      result = .failure(
        HarnessACPError.rpcError(
          method: pending.method, code: code, message: message, data: err["data"]))
    } else if let value = object["result"] {
      applyResponseConfigOptions(method: pending.method, result: value)
      result = .success(value)
    } else {
      if pending.method == "session/set_config_option" {
        confirmedApprovalModeState = nil
      }
      result = .failure(
        HarnessACPError.invalidResponse(
          method: pending.method, detail: "result または error がありません"))
    }
    settle(pending, requestId: reqId, with: result)
  }

  private func applyResponseConfigOptions(method: String, result: HarnessJSONValue) {
    switch method {
    case "session/new", "session/resume", "session/fork":
      if let rawOptions = result["configOptions"]?.arrayValue {
        let decoded = HarnessACPDecode.configOptions(rawOptions)
        configOptions = decoded
        updateModeObservation(from: decoded)
      }
    case "session/set_config_option":
      if let rawOptions = result["configOptions"]?.arrayValue {
        let decoded = HarnessACPDecode.configOptions(rawOptions)
        configOptions = decoded
        updateModeObservation(from: decoded)
      } else {
        confirmedApprovalModeState = nil
      }
    default:
      break
    }
  }

  private func enqueuePermissionRequest(
    id: HarnessJSONRPCID,
    request: HarnessACPPermissionRequest
  ) {
    guard !closing, !exited else { return }
    if let previous = pendingPermissions.removeValue(forKey: id) {
      previous.task?.cancel()
    }
    let token = nextPermissionToken
    nextPermissionToken &+= 1
    pendingPermissions[id] = PendingPermission(
      token: token, toolCallId: request.toolCall.toolCallId, task: nil)
    deliveryQueue.async { [weak self] in
      guard let self else { return }
      self.ioQueue.sync {
        guard !self.closing, !self.exited,
          var entry = self.pendingPermissions[id], entry.token == token
        else {
          return
        }
        let task = Task { [weak self] in
          guard let self else { return }
          let outcome = await self.events.onPermission(request)
          self.ioQueue.async {
            self.finishPermission(id: id, token: token, outcome: outcome)
          }
        }
        entry.task = task
        self.pendingPermissions[id] = entry
      }
    }
  }

  private func finishPermission(
    id: HarnessJSONRPCID,
    token: UInt64,
    outcome: HarnessACPPermissionOutcome
  ) {
    guard let entry = pendingPermissions[id], entry.token == token else { return }
    pendingPermissions.removeValue(forKey: id)
    guard !closing, !exited else { return }
    sendResult(id: id.jsonValue, result: outcome.jsonValue)
    turnLedger.answerPermission(toolCallId: entry.toolCallId)
    advanceWaitingSteer()
  }

  func cancelPermission(id: HarnessJSONRPCID, replyCancelled: Bool) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    guard let entry = pendingPermissions.removeValue(forKey: id) else { return }
    entry.task?.cancel()
    if replyCancelled, !closing, !exited {
      sendResult(id: id.jsonValue, result: HarnessACPPermissionOutcome.cancelled.jsonValue)
    }
    advanceWaitingSteer()
  }

  func handleProcessExit(_ reason: HarnessACPExitReason) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    guard !exited else { return }
    exited = true
    exitReason = reason
    cancelledRequestIds.removeAll()
    let rpcError = HarnessACPError.processExited(reason)
    let pending = pendingRPC
    pendingRPC.removeAll()
    for entry in pending.values {
      completeRPC(entry, with: .failure(rpcError))
    }
    let permissions = pendingPermissions
    pendingPermissions.removeAll()
    for entry in permissions.values {
      entry.task?.cancel()
    }
    advanceWaitingSteer()
    if established {
      let exitHandler = events.onExit
      deliveryQueue.async { exitHandler(reason) }
    }
  }
}
