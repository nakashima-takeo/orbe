import Foundation

extension HarnessACPConnection {
  func sendRequest(
    method: String,
    params: [String: HarnessJSONValue]
  ) async throws -> HarnessJSONValue {
    try await withCheckedThrowingContinuation { continuation in
      ioQueue.async { [self] in
        if exited, let reason = exitReason {
          deliveryQueue.async {
            continuation.resume(throwing: HarnessACPError.processExited(reason))
          }
          return
        }
        if closing {
          deliveryQueue.async { continuation.resume(throwing: HarnessACPError.connectionClosed) }
          return
        }
        let id = nextRequestId
        nextRequestId += 1
        let payload = HarnessJSONValue.object([
          "jsonrpc": .string("2.0"),
          "id": .int(id),
          "method": .string(method),
          "params": .object(params),
        ])
        guard let data = payload.encodeNDJSON() else {
          let err = HarnessACPError.invalidResponse(method: method, detail: "要求の符号化に失敗しました")
          deliveryQueue.async { continuation.resume(throwing: err) }
          return
        }
        pendingRPC[id] = PendingRPC(method: method, continuation: continuation)
        let wrote = process.write(data)
        if !wrote, exited, let pending = pendingRPC.removeValue(forKey: id) {
          let reason =
            exitReason
            ?? HarnessACPExitReason(cause: nil, exitCode: nil, signal: nil, stderrTail: "")
          resumeRPC(pending, with: .failure(HarnessACPError.processExited(reason)))
        }
      }
    }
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

  func resumeRPC(_ pending: PendingRPC, with result: Result<HarnessJSONValue, Error>) {
    deliveryQueue.async {
      pending.continuation.resume(with: result)
    }
  }

  func handleLine(_ line: Data) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) { return }
    guard let value = HarnessJSONValue.parse(line: line) else {
      sendError(id: .null, code: -32700, message: "parse error")
      return
    }
    switch value {
    case .array:
      sendError(id: .null, code: -32600, message: "invalid request")
    case .object(let obj):
      handleMessageObject(obj)
    default:
      sendError(id: .null, code: -32700, message: "parse error")
    }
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
      guard let rpcId = HarnessJSONRPCID(id),
        let request = HarnessACPDecode.permissionRequest(params)
      else {
        sendError(id: id, code: -32602, message: "invalid params")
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
      guard let update = HarnessACPDecode.sessionUpdate(params) else { return }
      if case .configOptionUpdate(let options) = update {
        configOptions = options
      }
      let handler = events.onUpdate
      deliveryQueue.async { handler(update) }
    case "$/cancel_request":
      guard let rpcId = HarnessJSONRPCID(params?["requestId"]) else { return }
      cancelPermission(id: rpcId, replyCancelled: true)
    default:
      break
    }
  }

  private func handleIncomingResponse(id: HarnessJSONValue, object: [String: HarnessJSONValue]) {
    guard case .int(let reqId) = id,
      let pending = pendingRPC.removeValue(forKey: reqId)
    else {
      return
    }
    if let err = object["error"]?.objectValue {
      let code = err["code"]?.intValue ?? -32603
      let message = err["message"]?.stringValue ?? "unknown error"
      resumeRPC(
        pending,
        with: .failure(
          HarnessACPError.rpcError(method: pending.method, code: code, message: message))
      )
    } else if let result = object["result"] {
      applyResponseConfigOptions(method: pending.method, result: result)
      resumeRPC(pending, with: .success(result))
    } else {
      let err = HarnessACPError.invalidResponse(
        method: pending.method,
        detail: "result または error がありません"
      )
      resumeRPC(pending, with: .failure(err))
    }
  }

  private func applyResponseConfigOptions(method: String, result: HarnessJSONValue) {
    switch method {
    case "session/new", "session/resume", "session/set_config_option":
      if let rawOptions = result["configOptions"]?.arrayValue {
        configOptions = HarnessACPDecode.configOptions(rawOptions)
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
    pendingPermissions[id] = PendingPermission(token: token, task: nil)
    deliveryQueue.async { [weak self] in
      guard let self else { return }
      let shouldStart = self.ioQueue.sync {
        !self.closing && !self.exited && self.pendingPermissions[id]?.token == token
      }
      guard shouldStart else { return }
      let task = Task { [weak self] in
        guard let self else { return }
        let outcome = await self.events.onPermission(request)
        self.ioQueue.async {
          self.finishPermission(id: id, token: token, outcome: outcome)
        }
      }
      self.ioQueue.async {
        if var entry = self.pendingPermissions[id], entry.token == token, !self.closing,
          !self.exited
        {
          entry.task = task
          self.pendingPermissions[id] = entry
        } else {
          task.cancel()
        }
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
  }

  func cancelPermission(id: HarnessJSONRPCID, replyCancelled: Bool) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    guard let entry = pendingPermissions.removeValue(forKey: id) else { return }
    entry.task?.cancel()
    if replyCancelled, !closing, !exited {
      sendResult(id: id.jsonValue, result: HarnessACPPermissionOutcome.cancelled.jsonValue)
    }
  }

  func handleProcessExit(_ reason: HarnessACPExitReason) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    guard !exited else { return }
    exited = true
    exitReason = reason
    let rpcError = HarnessACPError.processExited(reason)
    let pending = pendingRPC
    pendingRPC.removeAll()
    for entry in pending.values {
      resumeRPC(entry, with: .failure(rpcError))
    }
    let permissions = pendingPermissions
    pendingPermissions.removeAll()
    for entry in permissions.values {
      entry.task?.cancel()
    }
    if established {
      let exitHandler = events.onExit
      deliveryQueue.async { exitHandler(reason) }
    }
  }
}
