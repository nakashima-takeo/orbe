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

  var acceptsSteer: Bool { !turnRequestIds.isEmpty && steer == nil && !isCancelled }

  mutating func beginTurn(requestId: Int64) {
    self = Self(turnRequestIds: [requestId])
  }

  mutating func beginSteer(requestId: Int64, method: HarnessACPSteeringMethod) {
    steer = Steer(requestId: requestId, method: method)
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
      guard let method = info.steeringMethod, turnLedger.acceptsSteer else {
        deliveryQueue.async { onOutcome(.declined) }
        return
      }
      let onWrite = { [self] id in turnLedger.beginSteer(requestId: id, method: method) }
      switch method {
      case .steeringRequest:
        var params = promptParams(text)
        params["_meta"] = .object([
          "steering": .object(["idleBehavior": .string("promptRequired")])
        ])
        writeRequest(method: "_session/steering", params: params, onWrite: onWrite) { result in
          onOutcome((try? result.get()).map(HarnessACPDecode.steerOutcome) ?? .declined)
        }
      case .overlappingPrompt:
        let params = promptParams(text)
        writeRequest(method: "session/prompt", params: params, onWrite: onWrite) { result in
          onOutcome((try? result.get()) == nil ? .declined : .accepted)
        }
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
      if let steer = pendingRPC.updateValue(pending, forKey: steerId) {
        completeRPC(steer, with: .success(.null))
      }
    }
  }
}
