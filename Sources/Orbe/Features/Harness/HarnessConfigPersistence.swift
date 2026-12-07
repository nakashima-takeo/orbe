import Foundation

/// ハーネス設定 DB（リポジトリ信頼・役割割当・ローカル指示・チーム共有方針）の永続入口。
/// state の `harness/config/` フォルダの SQLite DB（`StateDatabase`、`user_version = 1`）を開く。
enum HarnessConfigPersistence {
  static let version: Int32 = 1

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

  static func isValidScopePath(_ path: String) -> Bool {
    HarnessRepositoryScope.isCanonicalScopePath(path)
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

enum HarnessRoleAssignmentScope: Equatable, Hashable, Sendable {
  case global
  case workspace(UUID)
}

enum HarnessRoleAssignmentSource: Equatable, Sendable {
  case workspaceOverride(UUID)
  case global
  case inherited
}

struct HarnessResolvedRoleAssignment: Equatable, Sendable {
  let assignment: HarnessRoleAssignment?
  let source: HarnessRoleAssignmentSource
  let globalAssignment: HarnessRoleAssignment?
  let workspaceOverride: HarnessRoleAssignment?

  static func resolve(
    roleName: String,
    workspaceId: UUID?,
    global: [String: HarnessRoleAssignment],
    workspace: [UUID: [String: HarnessRoleAssignment]]
  ) -> HarnessResolvedRoleAssignment {
    let globalValue = global[roleName]
    let workspaceValue = workspaceId.flatMap { workspace[$0]?[roleName] }
    if let workspaceId, let workspaceValue {
      return HarnessResolvedRoleAssignment(
        assignment: workspaceValue,
        source: .workspaceOverride(workspaceId),
        globalAssignment: globalValue,
        workspaceOverride: workspaceValue
      )
    }
    if let globalValue {
      return HarnessResolvedRoleAssignment(
        assignment: globalValue,
        source: .global,
        globalAssignment: globalValue,
        workspaceOverride: nil
      )
    }
    return HarnessResolvedRoleAssignment(
      assignment: nil,
      source: .inherited,
      globalAssignment: nil,
      workspaceOverride: nil
    )
  }
}

struct HarnessConfigSnapshot: Equatable, Sendable {
  let isAvailable: Bool
  let unavailableReason: String?
  let trustRecords: [HarnessTrustKey: HarnessTrustRecord]
  let globalRoleAssignments: [String: HarnessRoleAssignment]
  let workspaceRoleAssignments: [UUID: [String: HarnessRoleAssignment]]
  let instructions: HarnessConfigInstructionState

  init(
    isAvailable: Bool,
    unavailableReason: String?,
    trustRecords: [HarnessTrustKey: HarnessTrustRecord],
    globalRoleAssignments: [String: HarnessRoleAssignment],
    workspaceRoleAssignments: [UUID: [String: HarnessRoleAssignment]],
    instructions: HarnessConfigInstructionState = .empty
  ) {
    self.isAvailable = isAvailable
    self.unavailableReason = unavailableReason
    self.trustRecords = trustRecords
    self.globalRoleAssignments = globalRoleAssignments
    self.workspaceRoleAssignments = workspaceRoleAssignments
    self.instructions = instructions
  }

  static func unavailable(reason: String? = nil) -> HarnessConfigSnapshot {
    HarnessConfigSnapshot(
      isAvailable: false,
      unavailableReason: reason,
      trustRecords: [:],
      globalRoleAssignments: [:],
      workspaceRoleAssignments: [:],
      instructions: .empty
    )
  }

  static let emptyAvailable = HarnessConfigSnapshot(
    isAvailable: true,
    unavailableReason: nil,
    trustRecords: [:],
    globalRoleAssignments: [:],
    workspaceRoleAssignments: [:],
    instructions: .empty
  )

  func trustedDigest(
    scope: HarnessRepositoryScope, kind: HarnessTrustTargetKind, name: String
  ) -> String? {
    guard isAvailable else { return nil }
    return trustRecords[HarnessTrustKey(scope: scope, kind: kind, name: name)]?.digestSHA256
  }

  func resolveRoleAssignment(
    for roleName: String, workspaceId: UUID?
  ) -> HarnessResolvedRoleAssignment {
    guard isAvailable else {
      return HarnessResolvedRoleAssignment(
        assignment: nil, source: .inherited, globalAssignment: nil, workspaceOverride: nil)
    }
    return HarnessResolvedRoleAssignment.resolve(
      roleName: roleName,
      workspaceId: workspaceId,
      global: globalRoleAssignments,
      workspace: workspaceRoleAssignments
    )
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
    commonDir: HarnessGitCommonDir?
  ) -> HarnessResolvedSharedPolicy {
    guard isAvailable else { return .defaultPolicy }
    return HarnessResolvedSharedPolicy.resolve(
      file: file,
      agent: agent,
      commonDir: commonDir,
      global: instructions.globalSharedPolicies,
      repository: instructions.repositorySharedPolicies
    )
  }
}

enum HarnessConfigStoreError: Error, LocalizedError, Equatable {
  case databaseUnavailable(String)
  case invalidTargetName(String)
  case invalidRoleName(String)
  case invalidDigest(String)
  case invalidModel(String)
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
    case .instructionTooLarge(let maxBytes):
      "指示本文のサイズが上限（\(maxBytes) バイト）を超えています。"
    case .invalidInstructionContent(let detail):
      "指示本文の内容が不正です: \(detail)"
    case .operationFailed(let detail):
      "設定データベースの操作に失敗しました: \(detail)"
    }
  }
}
