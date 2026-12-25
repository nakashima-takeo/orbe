enum AgentStateIcon {
  enum Kind: Hashable, CaseIterable {
    case working, waiting, done, idle, dormant
  }

  private static let kinds: [String: Kind] = Dictionary(
    uniqueKeysWithValues: Kind.allCases.map { ($0.state, $0) })

  static func kind(state: String?) -> Kind? {
    guard let state else { return nil }
    return kinds[state]
  }

  static func tabKind(state: String?) -> Kind? {
    guard let state, AgentRollup.priorityOrder.contains(state) else { return nil }
    return kind(state: state)
  }

  static let curatedSymbols: [Kind: [String]] = [
    .working: ["gearshape", "arrow.triangle.2.circlepath"],
    .waiting: ["bubble.left", "hourglass"],
    .done: ["checkmark.circle.fill", "checkmark.seal"],
    .idle: ["moon.zzz", "powersleep"],
    .dormant: ["moon.zzz.fill", "zzz"],
  ]

  static func decode(_ map: [String: String]?) -> [Kind: String] {
    guard let map else { return [:] }
    var out: [Kind: String] = [:]
    for (state, symbol) in map where !symbol.isEmpty {
      if let k = kind(state: state) { out[k] = symbol }
    }
    return out
  }

  static func encode(_ map: [Kind: String]) -> [String: String] {
    Dictionary(uniqueKeysWithValues: map.map { ($0.key.state, $0.value) })
  }
}

extension AgentStateIcon.Kind {
  var state: String {
    switch self {
    case .working: return "working"
    case .waiting: return "waiting"
    case .done: return "done"
    case .idle: return "idle"
    case .dormant: return "dormant"
    }
  }
}
