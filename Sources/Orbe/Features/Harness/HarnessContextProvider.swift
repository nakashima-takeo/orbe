import Foundation

/// 外部 ACP アダプタの起動コマンド定義。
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

typealias HarnessAdapterLauncher = (HarnessAgentKind) throws -> HarnessAdapterCommand

/// 役割定義の所属層。再開時の同名すり替えを防ぐためセッションと DB に固定する。
enum HarnessRoleSource: String, Codable, Equatable, Hashable, Sendable {
  case user
  case repository
}

/// 役割名と所属層の組。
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
  let prompt: String
  let allowedSkills: [String]
  let allowedRoles: [String]

  var name: String { identity.name }
  var source: HarnessRoleSource { identity.source }

  init(
    identity: HarnessRoleIdentity,
    prompt: String = "",
    allowedSkills: [String] = [],
    allowedRoles: [String] = []
  ) {
    self.identity = identity
    self.prompt = prompt
    self.allowedSkills = allowedSkills
    self.allowedRoles = allowedRoles
  }
}

/// システムプロンプトを合成するセッションの立場（親・役割なしの子・役割ありの子）。`canSpawnAgent` は
/// ネスト深さの上限に達していないか。
enum HarnessPromptSessionContext: Equatable, Sendable {
  case root
  case rolelessChild(canSpawnAgent: Bool)
  case roleChild(HarnessRoleDefinition, canSpawnAgent: Bool)

  var roleDefinition: HarnessRoleDefinition? {
    if case .roleChild(let definition, _) = self { return definition }
    return nil
  }

  static func forSession(
    isRoot: Bool, role: HarnessRoleDefinition?, canSpawnAgent: Bool
  ) -> Self {
    if isRoot { return .root }
    if let role { return .roleChild(role, canSpawnAgent: canSpawnAgent) }
    return .rolelessChild(canSpawnAgent: canSpawnAgent)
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

/// スキル・役割カタログおよびシステムプロンプト合成の動的評価境界。
/// 親セッションからの評価は `callerRole == nil`、子・孫は自身の `roleIdentity` を渡す。
/// `callerRole` が指定された際に該当役割が失効・未存在・非信頼であれば fail-closed（利用不可）を返し、
/// `resolveRoleForResume` が `.available(definition)` を返す場合は `definition.identity == role` を満たす。
@MainActor
protocol HarnessContextProvider {
  func resolveSkill(name: String, callerRole: HarnessRoleIdentity?) -> HarnessSkillResolution
  func resolveRoleForStart(
    name: String,
    skillName: String?,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessStartRoleResolution
  func resolveRoleForResume(
    _ role: HarnessRoleIdentity,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessRoleResolution
  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String
  func withConnectionContext<T>(_ body: () throws -> T) rethrows -> T
}

extension HarnessContextProvider {
  func withConnectionContext<T>(_ body: () throws -> T) rethrows -> T {
    try body()
  }
}

/// カタログ未接続時の既定実装。すべてのスキル・役割を未利用可能として返す。
struct HarnessEmptyContextProvider: HarnessContextProvider, Sendable {
  // swiftlint:disable:next unneeded_synthesized_initializer
  nonisolated init() {}

  func resolveSkill(name: String, callerRole: HarnessRoleIdentity?) -> HarnessSkillResolution {
    .unavailable(reason: "スキル「\(name)」は利用できません。")
  }

  func resolveRoleForStart(
    name: String,
    skillName: String?,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessStartRoleResolution {
    .roleUnavailable(reason: "役割「\(name)」は利用できません。")
  }

  func resolveRoleForResume(
    _ role: HarnessRoleIdentity,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessRoleResolution {
    .unavailable(reason: "役割「\(role.name)」は利用できません。")
  }

  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String {
    session.roleDefinition?.prompt ?? ""
  }
}
