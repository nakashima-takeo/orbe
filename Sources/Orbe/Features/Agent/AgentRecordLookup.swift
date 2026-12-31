enum AgentRecordLookup<Value> {
  case found(Value)
  case absent
  case unavailable

  var value: Value? {
    if case .found(let value) = self { return value }
    return nil
  }
}

extension AgentRecordLookup: Equatable where Value: Equatable {}
