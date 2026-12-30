import Foundation

struct HarnessAdapterCommand: Equatable, Sendable {
  let executable: String
  let arguments: [String]
  let environment: [String: String]?

  init(
    executable: String,
    arguments: [String] = [],
    environment: [String: String]? = nil
  ) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
  }
}

typealias HarnessAdapterLauncher =
  @MainActor (HarnessAgentKind) async throws -> HarnessAdapterCommand

enum HarnessExtensionSource: String, Codable, Equatable, Hashable, Sendable {
  case user
  case repository
}

struct HarnessAgentIdentity: Hashable, Codable, Equatable, Sendable {
  let name: String
  let source: HarnessExtensionSource
}

struct HarnessPluginContext: Equatable, Sendable {
  struct RenamedMCPServer: Equatable, Sendable {
    let name: String
    let connectedName: String
  }

  let rootPath: String
  let renamedMCPServers: [RenamedMCPServer]
}

struct HarnessSkillDefinition: Equatable, Sendable {
  let name: String
  let directory: String
  var plugin: HarnessPluginContext?
  let body: String
}

struct HarnessAgentDefinition: Equatable, Sendable {
  let identity: HarnessAgentIdentity
  let plugin: HarnessPluginContext?
  let instructions: String?

  var name: String { identity.name }
  var source: HarnessExtensionSource { identity.source }

  init(
    identity: HarnessAgentIdentity, plugin: HarnessPluginContext? = nil, instructions: String? = nil
  ) {
    self.identity = identity
    self.plugin = plugin
    self.instructions = instructions
  }
}

enum HarnessPromptSessionContext: Equatable, Sendable {
  case root(agent: HarnessAgentDefinition?)
  case child(agent: HarnessAgentDefinition?, canSpawnAgent: Bool)

  var agentDefinition: HarnessAgentDefinition? {
    switch self {
    case .root(let agent), .child(let agent, _): agent
    }
  }

  static func forSession(
    isRoot: Bool, agent: HarnessAgentDefinition?, canSpawnAgent: Bool
  ) -> Self {
    isRoot ? .root(agent: agent) : .child(agent: agent, canSpawnAgent: canSpawnAgent)
  }
}

enum HarnessSkillResolution: Equatable, Sendable {
  case available(HarnessSkillDefinition)
  case unavailable(reason: String)
}

enum HarnessAgentResolution: Equatable, Sendable {
  case available(HarnessAgentDefinition)
  case unavailable(reason: String)
}

enum HarnessStartAgentResolution: Equatable, Sendable {
  case available(agent: HarnessAgentDefinition, skill: HarnessSkillDefinition?)
  case agentUnavailable(reason: String)
  case skillUnavailable(reason: String)
}

struct HarnessResolvedMCPServers: Equatable, Sendable {
  static let empty = HarnessResolvedMCPServers(servers: [], excluded: [])

  let servers: [HarnessACPMCPServer]
  let excluded: [HarnessExcludedMCPServer]
}

@MainActor
protocol HarnessContextProvider {
  func isTrusted(_ target: HarnessRepositoryTarget) -> Bool
  func resolveSkill(name: String) -> HarnessSkillResolution
  func resolveAgentForStart(name: String, skillName: String?) -> HarnessStartAgentResolution
  func resolveAgentForResume(_ agent: HarnessAgentIdentity) -> HarnessAgentResolution
  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String
  func resolveMCPServers(searchPATH: String?) -> HarnessResolvedMCPServers
  func withConnectionContext<T>(_ body: () throws -> T) rethrows -> T
  func captureHookResolutionSource() -> HarnessHookResolutionSource
}

extension HarnessContextProvider {
  func resolveMCPServers(searchPATH: String?) -> HarnessResolvedMCPServers {
    .empty
  }

  func withConnectionContext<T>(_ body: () throws -> T) rethrows -> T {
    try body()
  }

  func captureHookResolutionSource() -> HarnessHookResolutionSource {
    .none
  }
}

struct HarnessEmptyContextProvider: HarnessContextProvider, Sendable {
  // swiftlint:disable:next unneeded_synthesized_initializer
  nonisolated init() {}

  func isTrusted(_ target: HarnessRepositoryTarget) -> Bool { false }

  func resolveSkill(name: String) -> HarnessSkillResolution {
    .unavailable(reason: "スキル「\(name)」は利用できません。")
  }

  func resolveAgentForStart(name: String, skillName: String?) -> HarnessStartAgentResolution {
    .agentUnavailable(reason: "エージェント「\(name)」は利用できません。")
  }

  func resolveAgentForResume(_ agent: HarnessAgentIdentity) -> HarnessAgentResolution {
    .unavailable(reason: "エージェント「\(agent.name)」は利用できません。")
  }

  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String {
    session.agentDefinition?.instructions ?? ""
  }
}
