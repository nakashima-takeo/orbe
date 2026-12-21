import Foundation

/// ハーネス設定 DB（チーム共有ファイルの信頼・リポジトリ信頼・プラグイン有効／無効・ローカル指示・チーム共有方針・
/// フォールバック優先順・直近手動選択・プール温存）の永続入口。state の `harness/config/` フォルダの SQLite DB
/// （`StateDatabase`、`user_version = 3`）を開く。
enum HarnessConfigPersistence {
  static let version: Int32 = 3
  static let migrations: [StateDatabase.Migration] = [
    // v1 → v2: 単一の役割割り当て 2 表を撤去し、フォールバック関連の 7 表を作る（他の 6 表には触れない）。
    StateDatabase.Migration(from: 1) { db in
      try db.exec(
        """
        DROP TABLE global_role_assignments;
        DROP TABLE workspace_role_assignments;
        """)
      try db.exec(HarnessConfigDatabase.fallbackTablesSchema)
    },
    // v2 → v3: `repository_trust` のチーム共有ファイル行だけを `shared_instruction_trust` へ移し、
    // リポジトリ信頼とプラグイン有効／無効の 3 表を作る（他の 12 表には触れない）。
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

  /// テスト専用 seam。`TestIsolation.beginCase()` が `caseDir/harness/config` へ無条件設定する。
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

  static func millis(_ date: Date) -> Int64 {
    HarnessConversationPersistence.millis(date)
  }

  static func date(_ millis: Int64) -> Date {
    HarnessConversationPersistence.date(millis)
  }

  static func storedInstant(_ date: Date) -> Date {
    HarnessConversationPersistence.storedInstant(date)
  }

  static func decodeCanonicalUUID(_ raw: String?) -> UUID? {
    HarnessConversationPersistence.decodeCanonicalUUID(raw)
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

  init(
    isAvailable: Bool,
    unavailableReason: String?,
    sharedInstructionTrust:
      [HarnessSharedInstructionTrustKey: HarnessSharedInstructionTrustRecord] = [:],
    extensions: HarnessExtensionConfigState = .empty,
    fallback: HarnessFallbackConfigState = .empty,
    instructions: HarnessConfigInstructionState = .empty
  ) {
    self.isAvailable = isAvailable
    self.unavailableReason = unavailableReason
    self.sharedInstructionTrust = sharedInstructionTrust
    self.extensions = extensions
    self.fallback = fallback
    self.instructions = instructions
  }

  static func unavailable(reason: String? = nil) -> HarnessConfigSnapshot {
    HarnessConfigSnapshot(isAvailable: false, unavailableReason: reason)
  }

  static let emptyAvailable = HarnessConfigSnapshot(isAvailable: true, unavailableReason: nil)

  func trustedSharedInstructionDigest(
    scope: HarnessRepositoryScope, file: HarnessSharedInstructionFile
  ) -> String? {
    guard isAvailable else { return nil }
    return sharedInstructionTrust[HarnessSharedInstructionTrustKey(scope: scope, file: file)]?
      .digestSHA256
  }

  func isRepositoryTrusted(scope: HarnessRepositoryScope) -> Bool {
    isAvailable && extensions.trustedRepositories[scope] != nil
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

  /// 拡張カタログ読込の入力ポリシー。DB を利用できないときは信頼済みと無効化の判定を持たない。
  func extensionCatalogPolicy(
    target: HarnessRepositoryTarget?, workspaceId: UUID?
  ) -> HarnessExtensionCatalogPolicy {
    guard isAvailable else {
      return .unavailable(reason: unavailableReason ?? "設定データベースを利用できません。")
    }
    return .available(
      isRepositoryTrusted: target.map { isRepositoryTrusted(scope: $0.scope) } ?? false,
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

/// リポジトリ単位の信頼（`.orbe/` の拡張構成全体が対象。中身の変更では失効しない）。
struct HarnessTrustedRepository: Equatable, Sendable {
  let scope: HarnessRepositoryScope
  let trustedAt: Date
}

enum HarnessPluginScope: Equatable, Sendable {
  case global
  case workspace(UUID)
}

/// プラグインの有効／無効の解決結果。プラグインは既定で有効。
struct HarnessResolvedPluginEnablement: Equatable, Sendable {
  let isEnabled: Bool
  let isGloballyEnabled: Bool
  /// `nil` はグローバル継承。
  let workspaceOverride: Bool?
}

/// プラグイン有効／無効のメモリ上のコピー（DB の 2 表と 1 対 1）。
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

/// リポジトリ信頼とプラグイン有効／無効のメモリ上のコピー（DB の 3 表と 1 対 1）。
struct HarnessExtensionConfigState: Equatable, Sendable {
  var trustedRepositories: [HarnessRepositoryScope: HarnessTrustedRepository] = [:]
  var plugins = HarnessPluginConfigState()

  static let empty = HarnessExtensionConfigState()
}

/// フォールバック優先順・直近手動選択・プール温存のメモリ上のコピー（DB の 7 表と 1 対 1）。
struct HarnessFallbackConfigState: Equatable, Sendable {
  /// 空は行なし（グローバル側の空リストは行削除へ正規化する）。
  var globalChain: [HarnessFallbackCandidate] = []
  /// 値が空配列なら空の上書き（行あり）。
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

  /// 役割専用リストが非空ならそれだけを使う（全体順へは進めない）。未設定・WS の空上書きなら
  /// その workspace の実効全体順を使う。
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
