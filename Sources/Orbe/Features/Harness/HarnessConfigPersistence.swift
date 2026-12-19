import Foundation

/// ハーネス設定 DB（リポジトリ信頼・ローカル指示・チーム共有方針・フォールバック優先順・直近手動選択・プール温存）の
/// 永続入口。state の `harness/config/` フォルダの SQLite DB（`StateDatabase`、`user_version = 2`）を開く。
enum HarnessConfigPersistence {
  static let version: Int32 = 2
  /// v1 → v2: 単一の役割割り当て 2 表を撤去し、フォールバック関連の 7 表を作る（他の 6 表には触れない）。
  static let migrations: [StateDatabase.Migration] = [
    StateDatabase.Migration(from: 1) { db in
      try db.exec(
        """
        DROP TABLE global_role_assignments;
        DROP TABLE workspace_role_assignments;
        """)
      try db.exec(HarnessConfigDatabase.fallbackTablesSchema)
    }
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

  static func isValidTargetName(_ name: String, kind: HarnessTrustTargetKind) -> Bool {
    switch kind {
    case .skill:
      HarnessCatalogIdentifier.isValidSkillName(name)
    case .role:
      HarnessCatalogIdentifier.isValidRoleName(name)
    case .instructionFile:
      HarnessSharedInstructionFile(rawValue: name) != nil
    }
  }

  static func isValidRoleName(_ name: String) -> Bool {
    HarnessCatalogIdentifier.isValidRoleName(name)
  }

  static func isValidDigestSHA256(_ digest: String) -> Bool {
    let bytes = Array(digest.utf8)
    guard bytes.count == 64 else { return false }
    return bytes.allSatisfy {
      ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
        || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
    }
  }

  static func isValidModel(_ model: String) -> Bool {
    HarnessCatalogIdentifier.isValidModelName(model)
  }
}

enum HarnessTrustTargetKind: String, Codable, Equatable, Hashable, Sendable {
  case skill
  case role
  case instructionFile = "instruction_file"
}

struct HarnessTrustKey: Equatable, Hashable, Sendable {
  let scope: HarnessRepositoryScope
  let kind: HarnessTrustTargetKind
  let name: String
}

struct HarnessTrustRecord: Equatable, Sendable {
  let scope: HarnessRepositoryScope
  let kind: HarnessTrustTargetKind
  let name: String
  let digestSHA256: String
  let trustedAt: Date

  var key: HarnessTrustKey {
    HarnessTrustKey(scope: scope, kind: kind, name: name)
  }
}

struct HarnessConfigSnapshot: Equatable, Sendable {
  let isAvailable: Bool
  let unavailableReason: String?
  let trustRecords: [HarnessTrustKey: HarnessTrustRecord]
  let fallback: HarnessFallbackConfigState
  let instructions: HarnessConfigInstructionState

  init(
    isAvailable: Bool,
    unavailableReason: String?,
    trustRecords: [HarnessTrustKey: HarnessTrustRecord],
    fallback: HarnessFallbackConfigState = .empty,
    instructions: HarnessConfigInstructionState = .empty
  ) {
    self.isAvailable = isAvailable
    self.unavailableReason = unavailableReason
    self.trustRecords = trustRecords
    self.fallback = fallback
    self.instructions = instructions
  }

  static func unavailable(reason: String? = nil) -> HarnessConfigSnapshot {
    HarnessConfigSnapshot(isAvailable: false, unavailableReason: reason, trustRecords: [:])
  }

  static let emptyAvailable = HarnessConfigSnapshot(
    isAvailable: true, unavailableReason: nil, trustRecords: [:])

  func trustedDigest(
    scope: HarnessRepositoryScope, kind: HarnessTrustTargetKind, name: String
  ) -> String? {
    guard isAvailable else { return nil }
    return trustRecords[HarnessTrustKey(scope: scope, kind: kind, name: name)]?.digestSHA256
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

  var reservedPools: Set<HarnessQuotaPoolKey> {
    isAvailable ? fallback.reservedPools : []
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
  case invalidTargetName(String)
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
    case .invalidTargetName(let name):
      "信頼対象の名前が不正です: \(HarnessCatalogDiagnostic.safeLabel(name))"
    case .invalidRoleName(let name):
      "役割名が不正です: \(HarnessCatalogDiagnostic.safeLabel(name))"
    case .invalidDigest:
      "SHA-256 ダイジェストの形式が不正です。"
    case .invalidModel:
      "モデル名の形式が不正です。"
    case .invalidPoolId(let poolId):
      "利用枠 ID が不正です: \(HarnessCatalogDiagnostic.safeLabel(poolId))"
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
