import Foundation

/// 実行エンジン・プロンプト合成・`/` 補完向けの実行用ビュー。有効かつ信頼済みの実効定義のみを保持する。
struct HarnessCatalogRuntimeView: Equatable, Sendable {
  struct RejectionIndex: Equatable, Sendable {
    let inactiveSkillReasons: [String: String]
    let inactiveRoleReasons: [String: String]
    let inactiveRoleIdentityReasons: [HarnessRoleIdentity: String]
    let repositorySkillsIncomplete: Bool
    let userSkillsIncomplete: Bool
    let repositoryRolesIncomplete: Bool
    let userRolesIncomplete: Bool

    func skillReason(for name: String) -> String {
      if let reason = inactiveSkillReasons[name] { return reason }
      let label = HarnessCatalogDiagnostic.safeLabel(name)
      if let phrase = Self.incompleteLayersPhrase(
        repo: repositorySkillsIncomplete, user: userSkillsIncomplete)
      {
        return "スキル「\(label)」は\(phrase)の読み込みが不完全なため利用できません。"
      }
      return "スキル「\(label)」が見つかりません。"
    }

    func roleReason(for name: String) -> String {
      if let reason = inactiveRoleReasons[name] { return reason }
      let label = HarnessCatalogDiagnostic.safeLabel(name)
      if let phrase = Self.incompleteLayersPhrase(
        repo: repositoryRolesIncomplete, user: userRolesIncomplete)
      {
        return "役割「\(label)」は\(phrase)の読み込みが不完全なため利用できません。"
      }
      return "役割「\(label)」が見つかりません。"
    }

    func roleResumeReason(for role: HarnessRoleIdentity) -> String {
      if let reason = inactiveRoleIdentityReasons[role] { return reason }
      let label = HarnessCatalogDiagnostic.safeLabel(role.name)
      let layer = Self.layerName(role.source)
      let incomplete =
        role.source == .repository ? repositoryRolesIncomplete : userRolesIncomplete
      if incomplete {
        return "\(layer)の役割「\(label)」は\(layer)の読み込みが不完全なため利用できません。"
      }
      return "\(layer)の役割「\(label)」が見つかりません。"
    }

    static func layerName(_ source: HarnessRoleSource) -> String {
      source == .repository ? "リポジトリ層" : "ユーザー層"
    }

    private static func incompleteLayersPhrase(repo: Bool, user: Bool) -> String? {
      switch (repo, user) {
      case (true, true): "リポジトリ層とユーザー層"
      case (true, false): "リポジトリ層"
      case (false, true): "ユーザー層"
      case (false, false): nil
      }
    }
  }

  let skills: [HarnessRuntimeSkill]
  let roles: [HarnessRuntimeRole]
  let skillsByName: [String: HarnessRuntimeSkill]
  let rolesByName: [String: HarnessRuntimeRole]
  private let rejectionIndex: RejectionIndex

  init(
    skills: [HarnessRuntimeSkill],
    roles: [HarnessRuntimeRole],
    rejectionIndex: RejectionIndex
  ) {
    self.skills = skills
    self.roles = roles
    self.skillsByName = Dictionary(uniqueKeysWithValues: skills.map { ($0.name, $0) })
    self.rolesByName = Dictionary(uniqueKeysWithValues: roles.map { ($0.name, $0) })
    self.rejectionIndex = rejectionIndex
  }

  func resolveSkill(name: String, callerRole: HarnessRoleIdentity?) -> HarnessSkillResolution {
    let safeName = HarnessCatalogDiagnostic.safeLabel(name)
    guard let callerRole else {
      if let skill = skillsByName[name] { return .available(skill.definition) }
      return .unavailable(reason: rejectionIndex.skillReason(for: name))
    }
    guard let caller = activeCaller(for: callerRole) else {
      return .unavailable(reason: callerUnavailableReason(callerRole))
    }
    if let held = caller.heldSkills.first(where: { $0.name == name }) {
      return .unavailable(
        reason: Self.heldReason(kind: "スキル", name: safeName, reason: held.reason))
    }
    guard let resolved = caller.resolvedSkills.first(where: { $0.name == name }),
      let skill = skillsByName[name],
      skill.source == resolved.source
    else {
      let safeCaller = HarnessCatalogDiagnostic.safeLabel(callerRole.name)
      return .unavailable(
        reason: "役割「\(safeCaller)」にはスキル「\(safeName)」の使用が許可されていません。")
    }
    return .available(skill.definition)
  }

  func resolveRoleForStart(
    name: String,
    skillName: String?,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessStartRoleResolution {
    let target: HarnessRuntimeRole
    if let callerRole {
      guard let caller = activeCaller(for: callerRole) else {
        return .roleUnavailable(reason: callerUnavailableReason(callerRole))
      }
      let safeName = HarnessCatalogDiagnostic.safeLabel(name)
      if let held = caller.heldRoles.first(where: { $0.name == name }) {
        return .roleUnavailable(
          reason: Self.heldReason(kind: "役割", name: safeName, reason: held.reason))
      }
      guard let resolved = caller.resolvedRoles.first(where: { $0.name == name }),
        let found = rolesByName[name],
        found.source == resolved.source
      else {
        let safeCaller = HarnessCatalogDiagnostic.safeLabel(callerRole.name)
        return .roleUnavailable(
          reason: "役割「\(safeCaller)」には役割「\(safeName)」の起動が許可されていません。")
      }
      target = found
    } else {
      guard let found = rolesByName[name] else {
        return .roleUnavailable(reason: rejectionIndex.roleReason(for: name))
      }
      target = found
    }

    guard let skillName else {
      return .available(role: target.definition, skill: nil)
    }
    let safeSkill = HarnessCatalogDiagnostic.safeLabel(skillName)
    if let held = target.heldSkills.first(where: { $0.name == skillName }) {
      return .skillUnavailable(
        reason: Self.heldReason(kind: "スキル", name: safeSkill, reason: held.reason))
    }
    guard let resolvedSkill = target.resolvedSkills.first(where: { $0.name == skillName }),
      let skill = skillsByName[skillName],
      skill.source == resolvedSkill.source
    else {
      let safeRole = HarnessCatalogDiagnostic.safeLabel(target.name)
      return .skillUnavailable(
        reason: "役割「\(safeRole)」にはスキル「\(safeSkill)」の使用が許可されていません。")
    }
    return .available(role: target.definition, skill: skill.definition)
  }

  func resolveRoleForResume(
    _ role: HarnessRoleIdentity,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessRoleResolution {
    let safeName = HarnessCatalogDiagnostic.safeLabel(role.name)
    if let callerRole {
      guard let caller = activeCaller(for: callerRole) else {
        return .unavailable(reason: callerUnavailableReason(callerRole))
      }
      if let held = caller.heldRoles.first(where: { $0.name == role.name }) {
        return .unavailable(
          reason: heldResumeReason(for: role, safeName: safeName, reason: held.reason))
      }
      guard let resolved = caller.resolvedRoles.first(where: { $0.name == role.name }) else {
        let safeCaller = HarnessCatalogDiagnostic.safeLabel(callerRole.name)
        return .unavailable(
          reason: "役割「\(safeCaller)」には役割「\(safeName)」の継続が許可されていません。")
      }
      guard resolved.source == role.source else {
        return .unavailable(reason: sourceChangedReason(for: role))
      }
      guard let target = rolesByName[role.name], target.identity == role else {
        return .unavailable(reason: rejectionIndex.roleResumeReason(for: role))
      }
      return .available(target.definition)
    }
    guard let target = rolesByName[role.name] else {
      return .unavailable(reason: rejectionIndex.roleResumeReason(for: role))
    }
    guard target.identity == role else {
      return .unavailable(reason: sourceChangedReason(for: role))
    }
    return .available(target.definition)
  }

  /// 指定された所属層・名前の役割が利用できない場合の単体理由（未読込・不完全・被上書き・不在）を返す。
  func roleUnavailableReason(for role: HarnessRoleIdentity) -> String {
    if let reason = rejectionIndex.inactiveRoleIdentityReasons[role] {
      return reason
    }
    if role.source == .user, rolesByName[role.name]?.overridesUser == true {
      let safeName = HarnessCatalogDiagnostic.safeLabel(role.name)
      return "ユーザー層の役割「\(safeName)」は信頼済みリポジトリ定義で上書きされているため現在無効です。"
    }
    return rejectionIndex.roleResumeReason(for: role)
  }

  private func activeCaller(for callerRole: HarnessRoleIdentity) -> HarnessRuntimeRole? {
    guard let found = rolesByName[callerRole.name], found.identity == callerRole else {
      return nil
    }
    return found
  }

  private func callerUnavailableReason(_ callerRole: HarnessRoleIdentity) -> String {
    let safeName = HarnessCatalogDiagnostic.safeLabel(callerRole.name)
    if let current = rolesByName[callerRole.name], current.identity != callerRole {
      return "呼び出し元の役割「\(safeName)」は別の所属層の定義へ切り替わっているため利用できません。"
    }
    return "呼び出し元の役割「\(safeName)」は現在無効または未信頼のため利用できません。"
  }

  private func sourceChangedReason(for role: HarnessRoleIdentity) -> String {
    let safeName = HarnessCatalogDiagnostic.safeLabel(role.name)
    switch role.source {
    case .user:
      if let detail = rejectionIndex.inactiveRoleIdentityReasons[role] {
        return "\(detail)信頼済みリポジトリ定義で上書きされています。"
      }
      if rolesByName[role.name]?.overridesUser == true {
        return "役割「\(safeName)」は信頼済みリポジトリ定義で上書きされたため継続できません。"
      }
      return "\(rejectionIndex.roleResumeReason(for: role))リポジトリ層定義への切り替えは禁止されています。"
    case .repository:
      return "\(rejectionIndex.roleResumeReason(for: role))ユーザー層定義への切り替えは禁止されています。"
    }
  }

  private func heldResumeReason(
    for role: HarnessRoleIdentity, safeName: String, reason: HarnessReferenceHoldReason
  ) -> String {
    let causeSource = Self.holdCauseSource(reason)
    if role.source == causeSource {
      return Self.heldReason(kind: "役割", name: safeName, reason: reason)
    }
    if role.source == .user, causeSource == .repository, rolesByName[role.name]?.identity == role {
      return "ユーザー層の役割「\(safeName)」は、\(Self.holdCausePhrase(reason))ため保留中であり継続できません。"
    }
    return rejectionIndex.roleResumeReason(for: role)
  }

  private static func holdCauseSource(_ reason: HarnessReferenceHoldReason) -> HarnessRoleSource {
    switch reason {
    case .untrustedRepositoryEntry, .invalidRepositoryEntry, .layerUnavailable(.repository):
      .repository
    case .invalidUserEntry, .layerUnavailable(.user):
      .user
    }
  }

  private static func holdCausePhrase(_ reason: HarnessReferenceHoldReason) -> String {
    switch reason {
    case .untrustedRepositoryEntry:
      "リポジトリ定義が未信頼の"
    case .invalidRepositoryEntry:
      "リポジトリ定義が不正な"
    case .invalidUserEntry:
      "ユーザー定義が不正な"
    case .layerUnavailable(let source):
      "\(RejectionIndex.layerName(source))の読み込みが不完全な"
    }
  }

  private static func heldReason(
    kind: String, name: String, reason: HarnessReferenceHoldReason
  ) -> String {
    "\(kind)「\(name)」は\(holdCausePhrase(reason))ため保留中です。"
  }
}
