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

/// 起動コマンドの解決口。導入中の CLI は、導入の完了を待ってから解決する。
typealias HarnessAdapterLauncher =
  @MainActor (HarnessAgentKind) async throws -> HarnessAdapterCommand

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
  /// `nil` は指示なし（子システムプロンプトへ役割の指示を追記しない）。
  let instructions: String?

  var name: String { identity.name }
  var source: HarnessRoleSource { identity.source }

  init(identity: HarnessRoleIdentity, instructions: String? = nil) {
    self.identity = identity
    self.instructions = instructions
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

/// 接続へ送る MCP サーバーと、送信前に除外した外部 MCP サーバー。
struct HarnessResolvedMCPServers: Equatable, Sendable {
  static let empty = HarnessResolvedMCPServers(servers: [], excluded: [])

  let servers: [HarnessACPMCPServer]
  let excluded: [HarnessExcludedMCPServer]
}

/// スキル・役割カタログ・外部 MCP サーバーおよびシステムプロンプト合成の動的評価境界。
/// `resolveRoleForResume` が `.available(definition)` を返す場合は `definition.identity == role` を満たす。
@MainActor
protocol HarnessContextProvider {
  func resolveSkill(name: String) -> HarnessSkillResolution
  func resolveRoleForStart(name: String, skillName: String?) -> HarnessStartRoleResolution
  func resolveRoleForResume(_ role: HarnessRoleIdentity) -> HarnessRoleResolution
  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String
  /// 裸コマンドは `searchPATH`（子プロセスの実行環境の `PATH`）で解決する。
  func resolveMCPServers(searchPATH: String?) -> HarnessResolvedMCPServers
  func withConnectionContext<T>(_ body: () throws -> T) rethrows -> T
  /// フックの解決元を I/O なしで捕捉する（カタログの読込は発火後に裏のスレッドで行う）。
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

/// カタログ未接続時の既定実装。すべてのスキル・役割を未利用可能として返す。
struct HarnessEmptyContextProvider: HarnessContextProvider, Sendable {
  // swiftlint:disable:next unneeded_synthesized_initializer
  nonisolated init() {}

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
