import Foundation

struct HarnessACPTurnLedger: Equatable, Sendable {
  struct Steer: Equatable, Sendable {
    let requestId: Int64
    let method: HarnessACPSteeringMethod
  }

  enum Settlement: Equatable, Sendable {
    case completed(with: Set<Int64>)
    case turnMoved(to: Int64)
  }

  private(set) var turnRequestIds: Set<Int64> = []
  private(set) var steer: Steer?
  private(set) var isCancelled = false
  private(set) var answeredToolCallIds: Set<String> = []

  var acceptsSteer: Bool { !turnRequestIds.isEmpty && steer == nil && !isCancelled }

  mutating func beginTurn(requestId: Int64) {
    self = Self(turnRequestIds: [requestId])
  }

  mutating func beginSteer(requestId: Int64, method: HarnessACPSteeringMethod) {
    steer = Steer(requestId: requestId, method: method)
  }

  mutating func answerPermission(toolCallId: String) {
    answeredToolCallIds.insert(toolCallId)
  }

  mutating func resumeToolCall(id: String) {
    answeredToolCallIds.remove(id)
  }

  mutating func cancel() -> Steer? {
    isCancelled = true
    defer { steer = nil }
    if let steer, steer.method == .overlappingPrompt { turnRequestIds.insert(steer.requestId) }
    return steer
  }

  mutating func settle(requestId: Int64, succeeded: Bool) -> Settlement {
    if let steer, steer.requestId == requestId {
      self.steer = nil
      guard steer.method == .overlappingPrompt, succeeded else { return .completed(with: []) }
      return endTurn(answeredBy: requestId)
    }
    guard turnRequestIds.contains(requestId) else { return .completed(with: []) }
    if let steer, steer.method == .overlappingPrompt {
      self.steer = nil
      turnRequestIds = [steer.requestId]
      return .turnMoved(to: steer.requestId)
    }
    return endTurn(answeredBy: requestId)
  }

  private mutating func endTurn(answeredBy requestId: Int64) -> Settlement {
    defer { turnRequestIds = [] }
    return .completed(with: turnRequestIds.subtracting([requestId]))
  }
}

extension HarnessACPConnection {
  func promptParams(_ text: String) -> [String: HarnessJSONValue] {
    [
      "sessionId": .string(sessionId),
      "prompt": .array([.object(["type": .string("text"), "text": .string(text)])]),
    ]
  }

  func steer(_ text: String, onOutcome: @escaping (HarnessACPSteerOutcome) -> Void) {
    ioQueue.async { [self] in
      guard waitingSteer == nil else {
        deliveryQueue.async { onOutcome(.declined) }
        return
      }
      waitingSteer = WaitingSteer(text: text, onOutcome: onOutcome)
      advanceWaitingSteer()
    }
  }

  func advanceWaitingSteer() {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    guard let steer = waitingSteer else { return }
    guard let method = info.steeringMethod, turnLedger.acceptsSteer, !closing, !exited else {
      waitingSteer = nil
      deliveryQueue.async { steer.onOutcome(.declined) }
      return
    }
    // claude は、許可要求の回答を待つ間に届いた割り込みを受理しても、残りの作業がすべて終わるまで読まない。
    guard pendingPermissions.isEmpty else { return }
    // agy は、許可要求の回答を処理し終えるまで 2 つ目の session/prompt を拒否し、処理し終えるとそのツールの更新を送る。
    guard method == .steeringRequest || turnLedger.answeredToolCallIds.isEmpty else { return }
    waitingSteer = nil
    write(steer, by: method)
  }

  private func write(_ steer: WaitingSteer, by method: HarnessACPSteeringMethod) {
    let onWrite = { [self] id in turnLedger.beginSteer(requestId: id, method: method) }
    var params = promptParams(steer.text)
    switch method {
    case .steeringRequest:
      params["_meta"] = .object([
        "steering": .object(["idleBehavior": .string("promptRequired")])
      ])
      writeRequest(method: "_session/steering", params: params, onWrite: onWrite) { result in
        steer.onOutcome((try? result.get()).map(HarnessACPDecode.steerOutcome) ?? .declined)
      }
    case .overlappingPrompt:
      writeRequest(method: "session/prompt", params: params, onWrite: onWrite) { result in
        steer.onOutcome((try? result.get()) == nil ? .declined : .accepted)
      }
    }
  }

  func cancelSteering() {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    guard let steer = turnLedger.cancel(),
      let pending = pendingRPC.removeValue(forKey: steer.requestId)
    else { return }
    if steer.method == .overlappingPrompt {
      pendingRPC[steer.requestId] = PendingRPC(method: pending.method) { _ in }
    }
    completeRPC(pending, with: .failure(CancellationError()))
  }

  func settle(
    _ pending: PendingRPC, requestId: Int64, with result: Result<HarnessJSONValue, Error>
  ) {
    dispatchPrecondition(condition: .onQueue(ioQueue))
    let succeeded = (try? result.get()) != nil
    switch turnLedger.settle(requestId: requestId, succeeded: succeeded) {
    case .completed(let others):
      completeRPC(pending, with: result)
      for other in others.compactMap({ pendingRPC.removeValue(forKey: $0) }) {
        completeRPC(other, with: result)
      }
    case .turnMoved(let steerId):
      turnContextPosition.steer()
      if let steer = pendingRPC.updateValue(pending, forKey: steerId) {
        completeRPC(steer, with: .success(.null))
      }
    }
    advanceWaitingSteer()
  }
}
