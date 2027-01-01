import Foundation

struct HarnessAdapterCommand: Hashable, Sendable {
  struct AgyExecutable: Hashable, Sendable {
    let launchPath: String
    let realPath: String?

    let searchPath: String?

    init(_ launchPath: String, searchPath: String? = nil) {
      self.searchPath = searchPath
      self.launchPath = launchPath
      realPath =
        launchPath.hasPrefix("/")
        ? HarnessAdapterPathValidator.canonicalRealPathWithErrno(launchPath).path : nil
    }

    var isCurrent: Bool {
      guard let realPath else { return false }
      return HarnessAdapterPathValidator.canonicalRealPathWithErrno(launchPath).path == realPath
    }
  }

  struct AgyLaunch: Hashable, Sendable {
    var executable: AgyExecutable?
    let probePrefix: [String]?
    var cwd: String?
  }

  let executable: String
  let arguments: [String]
  private(set) var environment: [String: String]?
  let resolvesExecutableByPATH: Bool
  let customAdapterCommand: String?
  private(set) var agyLaunch: AgyLaunch?

  init(
    executable: String,
    arguments: [String] = [],
    environment: [String: String]? = nil,
    resolvesExecutableByPATH: Bool = true,
    customAdapterCommand: String? = nil,
    agyLaunch: AgyLaunch? = nil
  ) {
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    self.resolvesExecutableByPATH = resolvesExecutableByPATH
    self.customAdapterCommand = customAdapterCommand
    self.agyLaunch = agyLaunch
  }

  func inDirectory(_ cwd: String) -> Self {
    guard var launch = agyLaunch, launch.probePrefix == nil, launch.cwd == nil
    else { return self }
    launch.cwd = cwd
    if let executable = launch.executable, !executable.launchPath.hasPrefix("/") {
      if let search = executable.searchPath {
        let paths = search.split(separator: ":", omittingEmptySubsequences: false).map {
          $0.hasPrefix("/") ? String($0) : cwd + "/" + $0
        }
        launch.executable = ShellPATH.executable(
          named: executable.launchPath, in: paths.joined(separator: ":")
        ).map { AgyExecutable($0) }
      } else {
        launch.executable = AgyExecutable(cwd + "/" + executable.launchPath)
      }
    }
    var command = self
    command.agyLaunch = launch
    return command
  }

  func agySubcommand(_ arguments: [String]) -> HarnessAdapterCommand? {
    guard let prefix = agyLaunch?.probePrefix else { return nil }
    return HarnessAdapterCommand(
      executable: executable, arguments: prefix + arguments, environment: environment,
      resolvesExecutableByPATH: resolvesExecutableByPATH,
      customAdapterCommand: customAdapterCommand, agyLaunch: agyLaunch)
  }

  var agyModels: AgySubcommandResolution {
    guard let command = agySubcommand(["models"]) else { return .unsupportedCustomCommand(target) }
    return .command(command)
  }

  var target: HarnessAdapterCommand {
    guard !resolvesExecutableByPATH else { return self }
    var target = self
    target.environment?["PATH"] = nil
    return target
  }

  func hasSameTarget(as other: HarnessAdapterCommand) -> Bool {
    target == other.target
  }
}

extension HarnessAdapterCommand? {
  func hasSameTarget(as other: HarnessAdapterCommand?) -> Bool {
    switch (self, other) {
    case (nil, nil): true
    case (let command?, let other?): command.hasSameTarget(as: other)
    default: false
    }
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
  let name: String
  let rootPath: String
  let mcpServers: [HarnessMCPServerIdentity]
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
  var connectionNames: HarnessMCPConnectionNames = [:]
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
