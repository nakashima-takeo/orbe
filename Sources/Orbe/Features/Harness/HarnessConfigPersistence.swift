import Foundation

enum HarnessConfigPersistence {
  static let version: Int32 = 3
  static let migrations: [StateDatabase.Migration] = [
    StateDatabase.Migration(from: 1) { db in
      try db.exec(
        """
        DROP TABLE global_role_assignments;
        DROP TABLE workspace_role_assignments;
        """)
      try db.exec(HarnessConfigDatabase.fallbackTablesSchema)
    },
    StateDatabase.Migration(from: 2) { db in
      try db.exec(HarnessConfigDatabase.sharedInstructionTrustSchema)
      try db.exec(
        """
        INSERT INTO shared_instruction_trust (
          repo_scope_kind, repo_scope_path, file_name, digest_sha256, trusted_at
        )
        SELECT repo_scope_kind, repo_scope_path, target_name, digest_sha256, trusted_at
        FROM repository_trust
        WHERE target_kind = 'instruction_file';
        DROP TABLE repository_trust;
        """)
      try db.exec(HarnessConfigDatabase.extensionTablesSchema)
    },
  ]

  nonisolated(unsafe) static var folderOverride: URL?

  static var folder: URL? {
    if let override = folderOverride { return override }
    return StateDir.base()?
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("config", isDirectory: true)
  }

  enum Opening {
    case opened(HarnessConfigDatabase.Opened)
    case refused(String)
  }

  static func open(folder: URL? = nil) -> Opening {
    guard let target = folder ?? Self.folder else {
      return .refused("harness config database is unavailable: the state folder is unknown")
    }
    switch StateDatabase.open(
      folder: target,
      version: version,
      schema: HarnessConfigDatabase.schema,
      migrations: migrations,
      read: { try HarnessConfigDatabase.verifyAndLoadInitial($0) }
    ) {
    case .opened(let opened):
      return .opened(
        HarnessConfigDatabase.Opened(
          database: HarnessConfigDatabase(opened.database),
          initialState: opened.contents
        )
      )
    case .refused(let reason):
      return .refused("harness config database is unavailable: the database \(reason)")
    }
  }

  static func storedInstant(_ date: Date) -> Date {
    HarnessConversationPersistence.storedInstant(date)
  }

  static func isValidDigestSHA256(_ digest: String) -> Bool {
    let bytes = Array(digest.utf8)
    guard bytes.count == 64 else { return false }
    return bytes.allSatisfy {
      ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
        || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
    }
  }
}

struct HarnessSharedInstructionTrustKey: Equatable, Hashable, Sendable {
  let scope: HarnessRepositoryScope
  let file: HarnessSharedInstructionFile
}

struct HarnessSharedInstructionTrustRecord: Equatable, Sendable {
  let scope: HarnessRepositoryScope
  let file: HarnessSharedInstructionFile
  let digestSHA256: String
  let trustedAt: Date

  var key: HarnessSharedInstructionTrustKey {
    HarnessSharedInstructionTrustKey(scope: scope, file: file)
  }
}

struct HarnessConfigSnapshot: Equatable, Sendable {
  let isAvailable: Bool
  let unavailableReason: String?
  let sharedInstructionTrust:
    [HarnessSharedInstructionTrustKey: HarnessSharedInstructionTrustRecord]
  let extensions: HarnessExtensionConfigState
  let fallback: HarnessFallbackConfigState
  let instructions: HarnessConfigInstructionState
  let workspaceRoots: [String]
  let homeDirectory: String

  init(
    isAvailable: Bool,
    unavailableReason: String?,
    sharedInstructionTrust:
      [HarnessSharedInstructionTrustKey: HarnessSharedInstructionTrustRecord] = [:],
    extensions: HarnessExtensionConfigState = .empty,
    fallback: HarnessFallbackConfigState = .empty,
    instructions: HarnessConfigInstructionState = .empty,
    workspaceRoots: [String] = [],
    homeDirectory: String = NSHomeDirectory()
  ) {
    self.isAvailable = isAvailable
    self.unavailableReason = unavailableReason
    self.sharedInstructionTrust = sharedInstructionTrust
    self.extensions = extensions
    self.fallback = fallback
    self.instructions = instructions
    self.workspaceRoots = workspaceRoots
    self.homeDirectory = homeDirectory
  }

  static func unavailable(
    reason: String? = nil, workspaceRoots: [String] = []
  ) -> HarnessConfigSnapshot {
    HarnessConfigSnapshot(
      isAvailable: false, unavailableReason: reason, workspaceRoots: workspaceRoots)
  }

  static let emptyAvailable = HarnessConfigSnapshot(isAvailable: true, unavailableReason: nil)

  func trustedSharedInstructionDigest(
    scope: HarnessRepositoryScope, file: HarnessSharedInstructionFile
  ) -> String? {
    guard isAvailable else { return nil }
    return sharedInstructionTrust[HarnessSharedInstructionTrustKey(scope: scope, file: file)]?
      .digestSHA256
  }

  func trustBasis(of target: HarnessRepositoryTarget) -> HarnessTrustBasis? {
    if workspaceRoots.contains(where: { workspaceRoot($0, covers: target) }) { return .workspace }
    guard isAvailable, let repository = extensions.trustedRepositories[target.scope] else {
      return nil
    }
    return .recorded(repository)
  }

  private func workspaceRoot(_ root: String, covers target: HarnessRepositoryTarget) -> Bool {
    guard let workspace = HarnessRepositoryTarget.resolve(existingFolder: root),
      workspace.scope == target.scope
    else { return false }
    let reachesHomeDirectory =
      isHomeDirectory(workspace.worktreeRoot) || isHomeDirectory(target.worktreeRoot)
    return !reachesHomeDirectory || workspace == target
  }

  private func isHomeDirectory(_ path: String) -> Bool {
    HarnessRepositoryTarget.expandPathResolvingSymlinks(homeDirectory)
      .map(HarnessRepositoryScope.canonicalizeMacOSPrefix) == path
  }

  func disabledPlugins(workspaceId: UUID?) -> Set<String> {
    guard isAvailable else { return [] }
    return extensions.plugins.disabledPlugins(workspaceId: workspaceId)
  }

  func resolvePluginEnablement(
    for pluginName: String, workspaceId: UUID?
  ) -> HarnessResolvedPluginEnablement {
    (isAvailable ? extensions.plugins : .empty).resolve(pluginName, workspaceId: workspaceId)
  }

  func extensionCatalogPolicy(
    target: HarnessRepositoryTarget?, workspaceId: UUID?
  ) -> HarnessExtensionCatalogPolicy {
    guard isAvailable else {
      return .unavailable(reason: unavailableReason ?? "設定データベースを利用できません。")
    }
    return .available(
      isRepositoryTrusted: target.flatMap(trustBasis) != nil,
      disabledPlugins: disabledPlugins(workspaceId: workspaceId))
  }

  func resolveGlobalFallbackPriority(workspaceId: UUID?) -> HarnessResolvedFallbackPriority {
    guard isAvailable else { return .unset }
    return fallback.resolveGlobalFallbackPriority(workspaceId: workspaceId)
  }

  func resolveRoleFallbackPriority(
    for roleName: String, workspaceId: UUID?
  ) -> HarnessResolvedRoleFallbackPriority {
    fallbackStateIfAvailable.resolveRoleFallbackPriority(for: roleName, workspaceId: workspaceId)
  }

  func lastManualSelection() -> HarnessManualSelection? {
    guard isAvailable else { return nil }
    return fallback.lastManualSelection
  }

  func lastManualModel(for kind: HarnessAgentKind) -> String? {
    guard isAvailable else { return nil }
    return fallback.lastManualCLIModels[kind]
  }

  private var fallbackStateIfAvailable: HarnessFallbackConfigState {
    isAvailable ? fallback : .empty
  }

  func instruction(scope: HarnessInstructionScope) -> String? {
    guard isAvailable else { return nil }
    switch scope {
    case .global:
      return instructions.globalInstruction
    case .repository(let commonDir):
      return instructions.repositoryInstructions[commonDir]
    case .workspace(let workspaceId):
      return instructions.workspaceInstructions[workspaceId]
    }
  }

  func resolveSharedInstructionPolicy(
    file: HarnessSharedInstructionFile,
    agent: HarnessAgentKind,
    scope: HarnessRepositoryScope?
  ) -> HarnessResolvedSharedPolicy {
    guard isAvailable else { return .defaultPolicy }
    return HarnessResolvedSharedPolicy.resolve(
      file: file,
      agent: agent,
      scope: scope,
      global: instructions.globalSharedPolicies,
      repository: instructions.repositorySharedPolicies
    )
  }
}

enum HarnessTrustBasis: Equatable, Sendable {
  case workspace
  case recorded(HarnessTrustedRepository)
}

struct HarnessTrustedRepository: Equatable, Sendable {
  let scope: HarnessRepositoryScope
  let trustedAt: Date
}

enum HarnessPluginScope: Equatable, Sendable {
  case global
  case workspace(UUID)
}

struct HarnessResolvedPluginEnablement: Equatable, Sendable {
  let isEnabled: Bool
  let isGloballyEnabled: Bool
  let workspaceOverride: Bool?
}

struct HarnessPluginConfigState: Equatable, Sendable {
  var globalDisabled: Set<String> = []
  var workspaceOverrides: [UUID: [String: Bool]] = [:]

  static let empty = HarnessPluginConfigState()

  func resolve(_ pluginName: String, workspaceId: UUID?) -> HarnessResolvedPluginEnablement {
    let isGloballyEnabled = !globalDisabled.contains(pluginName)
    let override = workspaceId.flatMap { workspaceOverrides[$0]?[pluginName] }
    return HarnessResolvedPluginEnablement(
      isEnabled: override ?? isGloballyEnabled, isGloballyEnabled: isGloballyEnabled,
      workspaceOverride: override)
  }

  func disabledPlugins(workspaceId: UUID?) -> Set<String> {
    guard let overrides = workspaceId.flatMap({ workspaceOverrides[$0] }) else {
      return globalDisabled
    }
    var disabled = globalDisabled
    for (pluginName, isEnabled) in overrides {
      if isEnabled {
        disabled.remove(pluginName)
      } else {
        disabled.insert(pluginName)
      }
    }
    return disabled
  }
}

struct HarnessExtensionConfigState: Equatable, Sendable {
  var trustedRepositories: [HarnessRepositoryScope: HarnessTrustedRepository] = [:]
  var plugins = HarnessPluginConfigState()

  static let empty = HarnessExtensionConfigState()
}

struct HarnessFallbackConfigState: Equatable, Sendable {
  var globalChain: [HarnessFallbackCandidate] = []
  var workspaceChains: [UUID: [HarnessFallbackCandidate]] = [:]
  var globalRoleChains: [String: [HarnessFallbackCandidate]] = [:]
  var workspaceRoleChains: [UUID: [String: [HarnessFallbackCandidate]]] = [:]
  var lastManualAgent: HarnessAgentKind?
  var lastManualCLIModels: [HarnessAgentKind: String] = [:]
  var reservedPools: Set<HarnessQuotaPoolKey> = []

  static let empty = HarnessFallbackConfigState()

  var lastManualSelection: HarnessManualSelection? {
    lastManualAgent.map { HarnessManualSelection(kind: $0, model: lastManualCLIModels[$0]) }
  }

  func resolveGlobalFallbackPriority(workspaceId: UUID?) -> HarnessResolvedFallbackPriority {
    let override = workspaceId.flatMap { workspaceChains[$0] }
    if let workspaceId, let override {
      return HarnessResolvedFallbackPriority(
        effective: override, source: .workspaceOverride(workspaceId), globalChain: globalChain,
        workspaceOverride: override)
    }
    return HarnessResolvedFallbackPriority(
      effective: globalChain, source: globalChain.isEmpty ? .unset : .global,
      globalChain: globalChain, workspaceOverride: nil)
  }

  func resolveRoleFallbackPriority(
    for roleName: String, workspaceId: UUID?
  ) -> HarnessResolvedRoleFallbackPriority {
    let globalRole = globalRoleChains[roleName] ?? []
    let override = workspaceId.flatMap { workspaceRoleChains[$0]?[roleName] }
    if let workspaceId, let override, !override.isEmpty {
      return HarnessResolvedRoleFallbackPriority(
        effectiveChain: override, source: .workspaceOverride(workspaceId),
        globalRoleChain: globalRole, workspaceRoleOverride: override)
    }
    if override == nil, !globalRole.isEmpty {
      return HarnessResolvedRoleFallbackPriority(
        effectiveChain: globalRole, source: .global, globalRoleChain: globalRole,
        workspaceRoleOverride: nil)
    }
    let inherited = resolveGlobalFallbackPriority(workspaceId: workspaceId).effective
    return HarnessResolvedRoleFallbackPriority(
      effectiveChain: inherited, source: inherited.isEmpty ? .unset : .inheritedGlobalFallback,
      globalRoleChain: globalRole, workspaceRoleOverride: override)
  }
}

enum HarnessConfigStoreError: Error, LocalizedError, Equatable {
  case databaseUnavailable(String)
  case invalidPluginName(String)
  case invalidRoleName(String)
  case invalidDigest(String)
  case invalidModel(String)
  case invalidPoolId(String)
  case invalidFallbackChain
  case instructionTooLarge(maxBytes: Int)
  case invalidInstructionContent(String)
  case operationFailed(String)

  var errorDescription: String? {
    switch self {
    case .databaseUnavailable(let reason):
      "設定データベースを利用できません: \(reason)"
    case .invalidPluginName(let name):
      "プラグイン名が不正です: \(HarnessExtensionDiagnostic.safeLabel(name))"
    case .invalidRoleName(let name):
      "役割名が不正です: \(HarnessExtensionDiagnostic.safeLabel(name))"
    case .invalidDigest:
      "SHA-256 ダイジェストの形式が不正です。"
    case .invalidModel:
      "モデル名の形式が不正です。"
    case .invalidPoolId(let poolId):
      "利用枠 ID が不正です: \(HarnessExtensionDiagnostic.safeLabel(poolId))"
    case .invalidFallbackChain:
      "フォールバック優先順が不正です（重複または上限超過）。"
    case .instructionTooLarge(let maxBytes):
      "指示本文のサイズが上限（\(maxBytes) バイト）を超えています。"
    case .invalidInstructionContent(let detail):
      "指示本文の内容が不正です: \(detail)"
    case .operationFailed(let detail):
      "設定データベースの操作に失敗しました: \(detail)"
    }
  }
}
