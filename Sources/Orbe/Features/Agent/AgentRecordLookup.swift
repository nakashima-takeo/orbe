enum AgentRecordLookup<Value> {
  case found(Value)
  case absent
  case unavailable
}

extension AgentRecordLookup: Equatable where Value: Equatable {}
