import SwiftUI

@Observable final class AgentIconResolver {
  var symbols: [AgentStateIcon.Kind: String] = [:]

  func symbol(for kind: AgentStateIcon.Kind) -> String? { symbols[kind] }
}

private struct AgentIconResolverKey: EnvironmentKey {
  static let defaultValue = AgentIconResolver()
}

extension EnvironmentValues {
  var agentIconResolver: AgentIconResolver {
    get { self[AgentIconResolverKey.self] }
    set { self[AgentIconResolverKey.self] = newValue }
  }
}
