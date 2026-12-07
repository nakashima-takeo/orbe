import Foundation

extension HarnessCatalogResolver {
  struct ResolvedRoleRefs {
    let resolvedSkills: [HarnessResolvedReference]
    let heldSkills: [HarnessHeldReference]
    let resolvedRoles: [HarnessResolvedReference]
    let heldRoles: [HarnessHeldReference]
  }

  private enum ReferenceOutcome {
    case resolved(HarnessRoleSource)
    case held(HarnessReferenceHoldReason)
    case missing
  }

  private enum RepoReferenceStatus {
    case evaluated(
      trusted: Bool, valid: Bool, hasSavedTrust: Bool, untrustedReason: HarnessUntrustedReason?)
    case unverified

    var isUsable: Bool {
      if case .evaluated(let trusted, let valid, _, _) = self { return trusted && valid }
      return false
    }

    func holdReason(preferUntrusted: Bool) -> HarnessReferenceHoldReason {
      switch self {
      case .unverified:
        return .untrustedRepositoryEntry
      case .evaluated(let trusted, let valid, let hasSavedTrust, let untrustedReason):
        if preferUntrusted, !trusted {
          if hasSavedTrust, untrustedReason == .digestUnavailable {
            return .invalidRepositoryEntry
          }
          return .untrustedRepositoryEntry
        }
        return valid ? .untrustedRepositoryEntry : .invalidRepositoryEntry
      }
    }
  }

  private struct ReferenceLookupResult {
    let repo: RepoReferenceStatus?
    let userValid: Bool?
  }

  private struct ReferenceListConfig {
    let callerSource: HarnessRoleSource
    let repoIncomplete: Bool
    let userIncomplete: Bool
    let preferUntrusted: Bool
  }

  static func resolveRoleReferences(
    caller: EvaluatedRole, context: ResolutionContext, preferUntrusted: Bool
  ) -> ResolvedRoleRefs {
    let skillConfig = ReferenceListConfig(
      callerSource: caller.raw.source,
      repoIncomplete: context.input.repositorySkillsIncomplete,
      userIncomplete: context.input.userSkillsIncomplete,
      preferUntrusted: preferUntrusted
    )
    let skills = resolveReferenceList(
      names: caller.raw.allowedSkills,
      config: skillConfig,
      lookup: { lookupSkill($0, in: context) }
    )
    let roleConfig = ReferenceListConfig(
      callerSource: caller.raw.source,
      repoIncomplete: context.input.repositoryRolesIncomplete,
      userIncomplete: context.input.userRolesIncomplete,
      preferUntrusted: preferUntrusted
    )
    let roles = resolveReferenceList(
      names: caller.raw.allowedRoles,
      config: roleConfig,
      lookup: { lookupRole($0, in: context) }
    )
    return ResolvedRoleRefs(
      resolvedSkills: skills.resolved, heldSkills: skills.held,
      resolvedRoles: roles.resolved, heldRoles: roles.held)
  }

  static func formatInactiveReason(
    kind: String, name: String, repo: RepoEntry<EntryStatusSummary>?, user: EntryStatusSummary?,
    preferUntrusted: Bool
  ) -> String {
    switch repo {
    case .evaluated(let summary):
      return formatSingleInactiveReason(summary, preferUntrusted: preferUntrusted)
    case .unverified(let repoName, let reason):
      return formatUnverifiedReason(kind: kind, name: repoName, untrustedReason: reason)
    case nil:
      if let user {
        return formatSingleInactiveReason(user, preferUntrusted: preferUntrusted)
      }
      return "\(kind)「\(HarnessCatalogDiagnostic.safeLabel(name))」は利用できません。"
    }
  }

  static func formatUnverifiedReason(
    kind: String, name: String, untrustedReason: HarnessUntrustedReason
  ) -> String {
    formatUntrustedReason(
      kind: kind, safeName: HarnessCatalogDiagnostic.safeLabel(name), reason: untrustedReason)
  }

  static func formatSingleInactiveReason(
    _ summary: EntryStatusSummary, preferUntrusted: Bool
  ) -> String {
    let safe = HarnessCatalogDiagnostic.safeLabel(summary.name)
    let showUntrustedFirst =
      preferUntrusted && summary.source == .repository && summary.trustState == .untrusted
      && !(summary.hasSavedTrust && summary.untrustedReason == .digestUnavailable)
    if showUntrustedFirst {
      return formatUntrustedReason(
        kind: summary.kind, safeName: safe, reason: summary.untrustedReason)
    }
    if summary.validity == .invalid {
      let layer = summary.source == .repository ? "リポジトリ層" : "ユーザー層"
      return "\(layer)の\(summary.kind)「\(safe)」は定義が不正なため利用できません。"
    }
    if summary.source == .repository, summary.trustState == .untrusted {
      return formatUntrustedReason(
        kind: summary.kind, safeName: safe, reason: summary.untrustedReason)
    }
    return "\(summary.kind)「\(safe)」は利用できません。"
  }

  private static func lookupSkill(
    _ name: String, in context: ResolutionContext
  ) -> ReferenceLookupResult {
    ReferenceLookupResult(
      repo: context.repoSkills[name].map { entry in
        switch entry {
        case .evaluated(let skill):
          .evaluated(
            trusted: skill.trustState == .trusted, valid: skill.validity == .valid,
            hasSavedTrust: skill.hasSavedTrust, untrustedReason: skill.untrustedReason)
        case .unverified:
          .unverified
        }
      },
      userValid: context.userSkills[name].map { $0.validity == .valid }
    )
  }

  private static func lookupRole(
    _ name: String, in context: ResolutionContext
  ) -> ReferenceLookupResult {
    ReferenceLookupResult(
      repo: context.repoRoles[name].map { entry in
        switch entry {
        case .evaluated(let role):
          .evaluated(
            trusted: role.trustState == .trusted, valid: role.validity == .valid,
            hasSavedTrust: role.hasSavedTrust, untrustedReason: role.untrustedReason)
        case .unverified:
          .unverified
        }
      },
      userValid: context.userRoles[name].map { $0.validity == .valid }
    )
  }

  private static func resolveReferenceList(
    names: [String],
    config: ReferenceListConfig,
    lookup: (String) -> ReferenceLookupResult
  ) -> (resolved: [HarnessResolvedReference], held: [HarnessHeldReference]) {
    var resolved: [HarnessResolvedReference] = []
    var held: [HarnessHeldReference] = []
    for name in names {
      switch resolveReference(status: lookup(name), config: config) {
      case .resolved(let src): resolved.append(.init(name: name, source: src))
      case .held(let reason): held.append(.init(name: name, reason: reason))
      case .missing: break
      }
    }
    return (resolved, held)
  }

  private static func resolveReference(
    status: ReferenceLookupResult, config: ReferenceListConfig
  ) -> ReferenceOutcome {
    switch config.callerSource {
    case .repository:
      if let repo = status.repo {
        if repo.isUsable { return .resolved(.repository) }
        return .held(repo.holdReason(preferUntrusted: config.preferUntrusted))
      }
      if config.repoIncomplete { return .held(.layerUnavailable(.repository)) }
      if let userValid = status.userValid {
        return userValid ? .resolved(.user) : .held(.invalidUserEntry)
      }
      return config.userIncomplete ? .held(.layerUnavailable(.user)) : .missing
    case .user:
      if let repo = status.repo, repo.isUsable { return .resolved(.repository) }
      if let userValid = status.userValid {
        return userValid ? .resolved(.user) : .held(.invalidUserEntry)
      }
      if let repo = status.repo {
        return .held(repo.holdReason(preferUntrusted: config.preferUntrusted))
      }
      if config.userIncomplete { return .held(.layerUnavailable(.user)) }
      return config.repoIncomplete ? .held(.layerUnavailable(.repository)) : .missing
    }
  }

  private static func formatUntrustedReason(
    kind: String, safeName: String, reason: HarnessUntrustedReason?
  ) -> String {
    switch reason {
    case .storeUnavailable:
      "リポジトリ層の\(kind)「\(safeName)」は設定データベースが利用不可のため未信頼扱いです。"
    case .digestChanged:
      "リポジトリ層の\(kind)「\(safeName)」は内容が変更されたため再信頼が必要です。"
    case .notRecorded, .digestUnavailable, .none:
      "リポジトリ層の\(kind)「\(safeName)」は未信頼のため利用できません。"
    }
  }
}
