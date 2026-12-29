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

enum HarnessRoleSource: String, Codable, Equatable, Hashable, Sendable {
  case user
  case repository
}

struct HarnessRoleIdentity: Hashable, Codable, Equatable, Sendable {
  let name: String
  let source: HarnessRoleSource
}

struct HarnessSkillDefinition: Equatable, Sendable {
  let name: String
  let directory: String
  let body: String
}

struct HarnessRoleDefinition: Equatable, Sendable {
  let identity: HarnessRoleIdentity
  let instructions: String?

  var name: String { identity.name }
  var source: HarnessRoleSource { identity.source }

  init(identity: HarnessRoleIdentity, instructions: String? = nil) {
    self.identity = identity
    self.instructions = instructions
  }
}

enum HarnessPromptSessionContext: Equatable, Sendable {
  case root(role: HarnessRoleDefinition?)
  case child(role: HarnessRoleDefinition?, canSpawnAgent: Bool)

  var roleDefinition: HarnessRoleDefinition? {
    switch self {
    case .root(let role), .child(let role, _): role
    }
  }

  static func forSession(
    isRoot: Bool, role: HarnessRoleDefinition?, canSpawnAgent: Bool
  ) -> Self {
    isRoot ? .root(role: role) : .child(role: role, canSpawnAgent: canSpawnAgent)
  }
}

enum HarnessSkillResolution: Equatable, Sendable {
  case available(HarnessSkillDefinition)
  case unavailable(reason: String)
}

enum HarnessRoleResolution: Equatable, Sendable {
  case available(HarnessRoleDefinition)
  case unavailable(reason: String)
}

enum HarnessStartRoleResolution: Equatable, Sendable {
  case available(role: HarnessRoleDefinition, skill: HarnessSkillDefinition?)
  case roleUnavailable(reason: String)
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
  func resolveRoleForStart(name: String, skillName: String?) -> HarnessStartRoleResolution
  func resolveRoleForResume(_ role: HarnessRoleIdentity) -> HarnessRoleResolution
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

  func resolveRoleForStart(name: String, skillName: String?) -> HarnessStartRoleResolution {
    .roleUnavailable(reason: "役割「\(name)」は利用できません。")
  }

  func resolveRoleForResume(_ role: HarnessRoleIdentity) -> HarnessRoleResolution {
    .unavailable(reason: "役割「\(role.name)」は利用できません。")
  }

  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String {
    session.roleDefinition?.instructions ?? ""
  }
}
