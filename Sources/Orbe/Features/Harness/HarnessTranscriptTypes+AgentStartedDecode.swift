import Foundation

extension HarnessAgentStartedEntry {
  static func decode(
    from c: KeyedDecodingContainer<HarnessEntry.EntryCodingKeys>
  ) throws -> HarnessAgentStartedEntry {
    let agent = try c.decodeIfPresent(String.self, forKey: .agent)
    let agentSource = try c.decodeIfPresent(HarnessExtensionSource.self, forKey: .agentSource)
    let hasAgent = agent.map { !$0.isEmpty } ?? false
    guard hasAgent ? agentSource != nil : agent == nil && agentSource == nil else {
      throw DecodingError.dataCorruptedError(
        forKey: .agent, in: c,
        debugDescription: "agent-started の agent と agentSource は両方あるか両方無い必要があります。")
    }
    return HarnessAgentStartedEntry(
      child: try c.decode(String.self, forKey: .child),
      childKind: try c.decode(HarnessAgentKind.self, forKey: .childKind),
      agent: agent,
      agentSource: agentSource,
      skill: try c.decodeIfPresent(String.self, forKey: .skill),
      group: try c.decodeIfPresent(String.self, forKey: .group),
      model: try c.decodeIfPresent(String.self, forKey: .model),
      assigned: try c.decode(Bool.self, forKey: .assigned),
      explicitlySpecified: try c.decodeIfPresent(Bool.self, forKey: .explicitlySpecified)
        ?? false,
      autoFallbackDisabled: try c.decodeIfPresent(Bool.self, forKey: .autoFallbackDisabled)
        ?? false
    )
  }
}
