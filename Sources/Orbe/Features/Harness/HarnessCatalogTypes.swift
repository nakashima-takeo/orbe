import Foundation

enum HarnessTrustState: String, Equatable, Sendable {
  case trusted
  case untrusted
}

enum HarnessUntrustedReason: Equatable, Sendable {
  case notRecorded
  case digestChanged
  case storeUnavailable
  case digestUnavailable
}

enum HarnessEntryValidity: String, Equatable, Sendable {
  case valid
  case invalid
}

enum HarnessOverrideStatus: Equatable, Sendable {
  case none
  case overridesUser
  case overriddenByRepository
  case overrideCandidate
  case protectedFromCandidate
}

enum HarnessReferenceHoldReason: Equatable, Hashable, Sendable {
  case untrustedRepositoryEntry
  case invalidRepositoryEntry
  case invalidUserEntry
  case layerUnavailable(HarnessRoleSource)
}

struct HarnessSkillIdentity: Hashable, Codable, Equatable, Sendable {
  let name: String
  let source: HarnessRoleSource
}

struct HarnessResolvedReference: Equatable, Hashable, Sendable {
  let name: String
  let source: HarnessRoleSource
}

struct HarnessHeldReference: Equatable, Hashable, Sendable {
  let name: String
  let reason: HarnessReferenceHoldReason
}

struct HarnessRawSkillEntry: Equatable, Sendable {
  let name: String
  let source: HarnessRoleSource
  let directoryPath: String
  let filePath: String
  let description: String?
  let body: String?
  let digestSHA256: String?
  let diagnostics: [HarnessCatalogDiagnostic]
}

struct HarnessRawRoleEntry: Equatable, Sendable {
  let name: String
  let source: HarnessRoleSource
  let filePath: String
  let description: String?
  let body: String?
  let allowedSkills: [String]
  let allowedRoles: [String]
  let digestSHA256: String?
  let diagnostics: [HarnessCatalogDiagnostic]
}

struct HarnessRawCatalogInput: Equatable, Sendable {
  let repositoryTarget: HarnessRepositoryTarget?
  let workspaceId: UUID?
  let userSkills: [HarnessRawSkillEntry]
  let userRoles: [HarnessRawRoleEntry]
  let repositorySkills: [HarnessRawSkillEntry]
  let repositoryRoles: [HarnessRawRoleEntry]
  let skippedRepositorySkills: Set<String>
  let skippedRepositoryRoles: Set<String>
  let userSkillsIncomplete: Bool
  let userRolesIncomplete: Bool
  let repositorySkillsIncomplete: Bool
  let repositoryRolesIncomplete: Bool
  let repositorySkillsContentIncomplete: Bool
  let repositoryRolesContentIncomplete: Bool
  let layerDiagnostics: [HarnessCatalogLayerDiagnostic]

  init(
    repositoryTarget: HarnessRepositoryTarget? = nil,
    workspaceId: UUID? = nil,
    userSkills: [HarnessRawSkillEntry] = [],
    userRoles: [HarnessRawRoleEntry] = [],
    repositorySkills: [HarnessRawSkillEntry] = [],
    repositoryRoles: [HarnessRawRoleEntry] = [],
    skippedRepositorySkills: Set<String> = [],
    skippedRepositoryRoles: Set<String> = [],
    userSkillsIncomplete: Bool = false,
    userRolesIncomplete: Bool = false,
    repositorySkillsIncomplete: Bool = false,
    repositoryRolesIncomplete: Bool = false,
    repositorySkillsContentIncomplete: Bool = false,
    repositoryRolesContentIncomplete: Bool = false,
    layerDiagnostics: [HarnessCatalogLayerDiagnostic] = []
  ) {
    self.repositoryTarget = repositoryTarget
    self.workspaceId = workspaceId
    self.userSkills = userSkills
    self.userRoles = userRoles
    self.repositorySkills = repositorySkills
    self.repositoryRoles = repositoryRoles
    self.skippedRepositorySkills = skippedRepositorySkills
    self.skippedRepositoryRoles = skippedRepositoryRoles
    self.userSkillsIncomplete = userSkillsIncomplete
    self.userRolesIncomplete = userRolesIncomplete
    self.repositorySkillsIncomplete = repositorySkillsIncomplete
    self.repositoryRolesIncomplete = repositoryRolesIncomplete
    self.repositorySkillsContentIncomplete =
      repositorySkillsIncomplete || repositorySkillsContentIncomplete
    self.repositoryRolesContentIncomplete =
      repositoryRolesIncomplete || repositoryRolesContentIncomplete
    self.layerDiagnostics = layerDiagnostics
  }
}

struct HarnessSkillCatalogEntry: Equatable, Sendable {
  let identity: HarnessSkillIdentity
  let directoryPath: String
  let filePath: String
  let description: String?
  let body: String?
  let digestSHA256: String?
  let trustState: HarnessTrustState
  let untrustedReason: HarnessUntrustedReason?
  let validity: HarnessEntryValidity
  let diagnostics: [HarnessCatalogDiagnostic]
  let isActive: Bool
  let canTrust: Bool
  let overrideStatus: HarnessOverrideStatus

  var name: String { identity.name }
  var source: HarnessRoleSource { identity.source }
}

struct HarnessRoleCatalogEntry: Equatable, Sendable {
  let identity: HarnessRoleIdentity
  let filePath: String
  let description: String?
  let body: String?
  let allowedSkillNames: [String]
  let allowedRoleNames: [String]
  let digestSHA256: String?
  let trustState: HarnessTrustState
  let untrustedReason: HarnessUntrustedReason?
  let validity: HarnessEntryValidity
  let diagnostics: [HarnessCatalogDiagnostic]
  let isActive: Bool
  let canTrust: Bool
  let overrideStatus: HarnessOverrideStatus
  let resolvedSkills: [HarnessResolvedReference]
  let heldSkills: [HarnessHeldReference]
  let resolvedRoles: [HarnessResolvedReference]
  let heldRoles: [HarnessHeldReference]
  let assignmentResolution: HarnessResolvedRoleAssignment

  var name: String { identity.name }
  var source: HarnessRoleSource { identity.source }
}

/// 設定画面向けの全件ビュー。未信頼・不正・上書き候補・保留参照・層診断をすべて保持する。
struct HarnessCatalogFullView: Equatable, Sendable {
  let repositoryTarget: HarnessRepositoryTarget?
  let isConfigAvailable: Bool
  let configUnavailableReason: String?
  let skills: [HarnessSkillCatalogEntry]
  let roles: [HarnessRoleCatalogEntry]
  /// 層サイズ上限により本文未読込のまま除外した未信頼リポジトリスキル名（生 UTF-8 バイト列昇順）。
  let skippedRepositorySkills: [String]
  /// 層サイズ上限により本文未読込のまま除外した未信頼リポジトリ役割名（生 UTF-8 バイト列昇順）。
  let skippedRepositoryRoles: [String]
  let layerDiagnostics: [HarnessCatalogLayerDiagnostic]
  let userSkillsIncomplete: Bool
  let userRolesIncomplete: Bool
  /// リポジトリ層スキルの解決用不完全フラグ（不正パス・コンテナ異常・走査上限・信頼済み候補のバイト上限超過）。
  let repositorySkillsIncomplete: Bool
  /// リポジトリ層役割の解決用不完全フラグ（不正パス・コンテナ異常・走査上限・信頼済み候補のバイト上限超過）。
  let repositoryRolesIncomplete: Bool
  /// リポジトリ層スキルの内容読込不完全フラグ（解決用不完全および未信頼／DB 不可候補の層サイズ上限超過を含む）。
  let repositorySkillsContentIncomplete: Bool
  /// リポジトリ層役割の内容読込不完全フラグ（解決用不完全および未信頼／DB 不可候補の層サイズ上限超過を含む）。
  let repositoryRolesContentIncomplete: Bool

  init(
    repositoryTarget: HarnessRepositoryTarget?,
    isConfigAvailable: Bool,
    configUnavailableReason: String?,
    skills: [HarnessSkillCatalogEntry],
    roles: [HarnessRoleCatalogEntry],
    skippedRepositorySkills: [String] = [],
    skippedRepositoryRoles: [String] = [],
    layerDiagnostics: [HarnessCatalogLayerDiagnostic],
    userSkillsIncomplete: Bool,
    userRolesIncomplete: Bool,
    repositorySkillsIncomplete: Bool,
    repositoryRolesIncomplete: Bool,
    repositorySkillsContentIncomplete: Bool = false,
    repositoryRolesContentIncomplete: Bool = false
  ) {
    self.repositoryTarget = repositoryTarget
    self.isConfigAvailable = isConfigAvailable
    self.configUnavailableReason = configUnavailableReason
    self.skills = skills
    self.roles = roles
    self.skippedRepositorySkills = skippedRepositorySkills
    self.skippedRepositoryRoles = skippedRepositoryRoles
    self.layerDiagnostics = layerDiagnostics
    self.userSkillsIncomplete = userSkillsIncomplete
    self.userRolesIncomplete = userRolesIncomplete
    self.repositorySkillsIncomplete = repositorySkillsIncomplete
    self.repositoryRolesIncomplete = repositoryRolesIncomplete
    self.repositorySkillsContentIncomplete =
      repositorySkillsIncomplete || repositorySkillsContentIncomplete
    self.repositoryRolesContentIncomplete =
      repositoryRolesIncomplete || repositoryRolesContentIncomplete
  }

  var untrustedSkillCount: Int {
    skills.filter(\.canTrust).count
  }

  var untrustedRoleCount: Int {
    roles.filter(\.canTrust).count
  }

  var invalidSkillCount: Int {
    skills.filter { $0.validity == .invalid }.count
  }

  var invalidRoleCount: Int {
    roles.filter { $0.validity == .invalid }.count
  }
}

struct HarnessRuntimeSkill: Equatable, Sendable {
  let definition: HarnessSkillDefinition
  let description: String
  let source: HarnessRoleSource
  let overridesUser: Bool

  var name: String { definition.name }
}

struct HarnessRuntimeRole: Equatable, Sendable {
  let definition: HarnessRoleDefinition
  let description: String
  let overridesUser: Bool
  let resolvedSkills: [HarnessResolvedReference]
  let resolvedRoles: [HarnessResolvedReference]
  let heldSkills: [HarnessHeldReference]
  let heldRoles: [HarnessHeldReference]

  var identity: HarnessRoleIdentity { definition.identity }
  var name: String { definition.name }
  var source: HarnessRoleSource { definition.source }
}

struct HarnessCatalog: Equatable, Sendable {
  let full: HarnessCatalogFullView
  let runtime: HarnessCatalogRuntimeView
}
