import Foundation

extension HarnessCatalogResolver {
  private enum ReferenceOutcome {
    case resolved(HarnessRoleSource)
    case held(HarnessReferenceHoldReason)
    case missing
  }

  private struct ResolvedRoleRefs {
    let resolvedSkills: [HarnessResolvedReference]
    let heldSkills: [HarnessHeldReference]
    let resolvedRoles: [HarnessResolvedReference]
    let heldRoles: [HarnessHeldReference]
  }

  private struct SkillViews {
    var full: [HarnessSkillCatalogEntry] = []
    var runtime: [HarnessRuntimeSkill] = []
    var inactiveReasons: [String: String] = [:]
  }

  private struct RoleViews {
    var full: [HarnessRoleCatalogEntry] = []
    var runtime: [HarnessRuntimeRole] = []
    var inactiveReasons: [String: String] = [:]
    var inactiveIdentityReasons: [HarnessRoleIdentity: String] = [:]
  }

  static func buildViews(context: ResolutionContext) -> HarnessCatalog {
    let skillViews = buildSkillViews(context: context)
    let roleViews = buildRoleViews(context: context)
    let input = context.input

    let full = HarnessCatalogFullView(
      repositoryTarget: input.repositoryTarget,
      isConfigAvailable: context.config.isAvailable,
      configUnavailableReason: context.config.unavailableReason,
      skills: skillViews.full,
      roles: roleViews.full,
      layerDiagnostics: input.layerDiagnostics,
      userSkillsIncomplete: input.userSkillsIncomplete,
      userRolesIncomplete: input.userRolesIncomplete,
      repositorySkillsIncomplete: input.repositorySkillsIncomplete,
      repositoryRolesIncomplete: input.repositoryRolesIncomplete
    )
    let runtime = HarnessCatalogRuntimeView(
      skills: skillViews.runtime,
      roles: roleViews.runtime,
      rejectionIndex: HarnessCatalogRuntimeView.RejectionIndex(
        inactiveSkillReasons: skillViews.inactiveReasons,
        inactiveRoleReasons: roleViews.inactiveReasons,
        inactiveRoleIdentityReasons: roleViews.inactiveIdentityReasons,
        skillLayerIncomplete: firstIncomplete(
          repo: input.repositorySkillsIncomplete, user: input.userSkillsIncomplete),
        roleLayerIncomplete: firstIncomplete(
          repo: input.repositoryRolesIncomplete, user: input.userRolesIncomplete)
      )
    )
    return HarnessCatalog(full: full, runtime: runtime)
  }

  private static func buildSkillViews(context: ResolutionContext) -> SkillViews {
    var result = SkillViews()
    let allNames = Set(context.userSkills.keys).union(context.repoSkills.keys).sorted()
    for name in allNames {
      let repo = context.repoSkills[name]
      let user = context.userSkills[name]
      let repoActive = repo?.isUsable ?? false
      let userActive = !repoActive && (user?.isUsable ?? false)
      let hasBoth = repo != nil && user != nil

      if let repo {
        let options = SkillAppendOptions(
          isActive: repoActive,
          overridesUser: hasBoth,
          status: overrideStatus(
            for: .repository, repoUsable: repoActive, userValid: user?.validity == .valid,
            hasBoth: hasBoth),
          configAvailable: context.config.isAvailable
        )
        appendSkill(repo, options: options, into: &result)
      }
      if let user {
        let options = SkillAppendOptions(
          isActive: userActive,
          overridesUser: false,
          status: overrideStatus(
            for: .user, repoUsable: repoActive, userValid: user.validity == .valid,
            hasBoth: hasBoth),
          configAvailable: context.config.isAvailable
        )
        appendSkill(user, options: options, into: &result)
      }
      if !repoActive, !userActive {
        result.inactiveReasons[name] = formatInactiveReason(
          kind: "スキル", name: name, repo: repo?.statusSummary(kind: "スキル"),
          user: user?.statusSummary(kind: "スキル"))
      }
    }
    return result
  }

  private struct SkillAppendOptions {
    let isActive: Bool
    let overridesUser: Bool
    let status: HarnessOverrideStatus
    let configAvailable: Bool
  }

  private static func appendSkill(
    _ entry: EvaluatedSkill,
    options: SkillAppendOptions,
    into result: inout SkillViews
  ) {
    let canTrust =
      options.configAvailable && entry.raw.source == .repository && entry.trustState == .untrusted
      && entry.raw.digestSHA256 != nil && entry.validity == .valid
    result.full.append(
      HarnessSkillCatalogEntry(
        identity: HarnessSkillIdentity(name: entry.raw.name, source: entry.raw.source),
        directoryPath: entry.raw.directoryPath,
        filePath: entry.raw.filePath,
        description: entry.raw.description,
        body: entry.raw.body,
        digestSHA256: entry.raw.digestSHA256,
        trustState: entry.trustState,
        untrustedReason: entry.untrustedReason,
        validity: entry.validity,
        diagnostics: entry.diagnostics,
        isActive: options.isActive,
        canTrust: canTrust,
        overrideStatus: options.status
      ))
    if options.isActive, let description = entry.raw.description, let body = entry.raw.body {
      result.runtime.append(
        HarnessRuntimeSkill(
          definition: HarnessSkillDefinition(
            name: entry.raw.name, directory: entry.raw.directoryPath, body: body),
          description: description,
          source: entry.raw.source,
          overridesUser: options.overridesUser
        ))
    }
  }

  private static func buildRoleViews(context: ResolutionContext) -> RoleViews {
    var result = RoleViews()
    let allNames = Set(context.userRoles.keys).union(context.repoRoles.keys).sorted()
    for name in allNames {
      let repo = context.repoRoles[name]
      let user = context.userRoles[name]
      let repoActive = repo?.isUsable ?? false
      let userActive = !repoActive && (user?.isUsable ?? false)
      let hasBoth = repo != nil && user != nil
      let assignment = context.config.resolveRoleAssignment(
        for: name, workspaceId: context.input.workspaceId)

      if let repo {
        let status = overrideStatus(
          for: .repository, repoUsable: repoActive, userValid: user?.validity == .valid,
          hasBoth: hasBoth)
        let options = RoleAppendOptions(
          isActive: repoActive, status: status, assignment: assignment,
          overridesUser: hasBoth, recordIdentityReason: !repoActive)
        recordRoleEntry(repo, options: options, context: context, into: &result)
      }
      if let user {
        let status = overrideStatus(
          for: .user, repoUsable: repoActive, userValid: user.validity == .valid,
          hasBoth: hasBoth)
        let options = RoleAppendOptions(
          isActive: userActive, status: status, assignment: assignment,
          overridesUser: false, recordIdentityReason: !userActive && !repoActive)
        recordRoleEntry(user, options: options, context: context, into: &result)
      }
      if !repoActive, !userActive {
        result.inactiveReasons[name] = formatInactiveReason(
          kind: "役割", name: name, repo: repo?.statusSummary(kind: "役割"),
          user: user?.statusSummary(kind: "役割"))
      }
    }
    return result
  }

  private struct RoleAppendOptions {
    let isActive: Bool
    let status: HarnessOverrideStatus
    let assignment: HarnessResolvedRoleAssignment
    let overridesUser: Bool
    let recordIdentityReason: Bool
  }

  private static func recordRoleEntry(
    _ entry: EvaluatedRole,
    options: RoleAppendOptions,
    context: ResolutionContext,
    into result: inout RoleViews
  ) {
    let refs = resolveRoleReferences(caller: entry, context: context)
    let identity = HarnessRoleIdentity(name: entry.raw.name, source: entry.raw.source)
    let canTrust =
      context.config.isAvailable && entry.raw.source == .repository
      && entry.trustState == .untrusted && entry.raw.digestSHA256 != nil
      && entry.validity == .valid
    result.full.append(
      HarnessRoleCatalogEntry(
        identity: identity,
        filePath: entry.raw.filePath,
        description: entry.raw.description,
        body: entry.raw.body,
        allowedSkillNames: entry.raw.allowedSkills,
        allowedRoleNames: entry.raw.allowedRoles,
        digestSHA256: entry.raw.digestSHA256,
        trustState: entry.trustState,
        untrustedReason: entry.untrustedReason,
        validity: entry.validity,
        diagnostics: entry.diagnostics,
        isActive: options.isActive,
        canTrust: canTrust,
        overrideStatus: options.status,
        resolvedSkills: refs.resolvedSkills,
        heldSkills: refs.heldSkills,
        resolvedRoles: refs.resolvedRoles,
        heldRoles: refs.heldRoles,
        assignmentResolution: options.assignment
      ))
    if options.isActive, let description = entry.raw.description, let body = entry.raw.body {
      result.runtime.append(
        HarnessRuntimeRole(
          definition: HarnessRoleDefinition(
            identity: identity,
            prompt: body,
            allowedSkills: entry.raw.allowedSkills,
            allowedRoles: entry.raw.allowedRoles,
            assignment: options.assignment.assignment
          ),
          description: description,
          overridesUser: options.overridesUser,
          resolvedSkills: refs.resolvedSkills,
          resolvedRoles: refs.resolvedRoles,
          heldSkills: refs.heldSkills,
          heldRoles: refs.heldRoles
        ))
    } else if options.recordIdentityReason {
      result.inactiveIdentityReasons[identity] = formatSingleInactiveReason(
        entry.statusSummary(kind: "役割"))
    }
  }

  private static func resolveRoleReferences(
    caller: EvaluatedRole, context: ResolutionContext
  ) -> ResolvedRoleRefs {
    let skills = resolveReferenceList(
      names: caller.raw.allowedSkills,
      callerSource: caller.raw.source,
      repoIncomplete: context.input.repositorySkillsIncomplete,
      userIncomplete: context.input.userSkillsIncomplete
    ) { name in
      (
        context.repoSkills[name].map { ($0.trustState == .trusted, $0.validity == .valid) },
        context.userSkills[name].map { $0.validity == .valid }
      )
    }
    let roles = resolveReferenceList(
      names: caller.raw.allowedRoles,
      callerSource: caller.raw.source,
      repoIncomplete: context.input.repositoryRolesIncomplete,
      userIncomplete: context.input.userRolesIncomplete
    ) { name in
      (
        context.repoRoles[name].map { ($0.trustState == .trusted, $0.validity == .valid) },
        context.userRoles[name].map { $0.validity == .valid }
      )
    }
    return ResolvedRoleRefs(
      resolvedSkills: skills.resolved, heldSkills: skills.held,
      resolvedRoles: roles.resolved, heldRoles: roles.held)
  }

  private static func resolveReferenceList(
    names: [String],
    callerSource: HarnessRoleSource,
    repoIncomplete: Bool,
    userIncomplete: Bool,
    lookup: (String) -> (repo: (trusted: Bool, valid: Bool)?, userValid: Bool?)
  ) -> (resolved: [HarnessResolvedReference], held: [HarnessHeldReference]) {
    var resolved: [HarnessResolvedReference] = []
    var held: [HarnessHeldReference] = []
    for name in names {
      let status = lookup(name)
      switch resolveReference(
        callerSource: callerSource,
        repoStatus: status.repo,
        userValid: status.userValid,
        repoIncomplete: repoIncomplete,
        userIncomplete: userIncomplete
      ) {
      case .resolved(let src): resolved.append(.init(name: name, source: src))
      case .held(let reason): held.append(.init(name: name, reason: reason))
      case .missing: break
      }
    }
    return (resolved, held)
  }

  private static func resolveReference(
    callerSource: HarnessRoleSource,
    repoStatus: (trusted: Bool, valid: Bool)?,
    userValid: Bool?,
    repoIncomplete: Bool,
    userIncomplete: Bool
  ) -> ReferenceOutcome {
    switch callerSource {
    case .repository:
      if let repo = repoStatus {
        if repo.trusted && repo.valid { return .resolved(.repository) }
        return .held(repo.valid ? .untrustedRepositoryEntry : .invalidRepositoryEntry)
      }
      if repoIncomplete { return .held(.layerUnavailable(.repository)) }
      if let userValid { return userValid ? .resolved(.user) : .held(.invalidUserEntry) }
      return userIncomplete ? .held(.layerUnavailable(.user)) : .missing
    case .user:
      if let repo = repoStatus, repo.trusted && repo.valid { return .resolved(.repository) }
      if let userValid { return userValid ? .resolved(.user) : .held(.invalidUserEntry) }
      if let repo = repoStatus {
        return .held(repo.valid ? .untrustedRepositoryEntry : .invalidRepositoryEntry)
      }
      if userIncomplete { return .held(.layerUnavailable(.user)) }
      return repoIncomplete ? .held(.layerUnavailable(.repository)) : .missing
    }
  }

  private static func overrideStatus(
    for source: HarnessRoleSource, repoUsable: Bool, userValid: Bool, hasBoth: Bool
  ) -> HarnessOverrideStatus {
    guard hasBoth else { return .none }
    switch source {
    case .repository:
      return repoUsable ? .overridesUser : .overrideCandidate
    case .user:
      if repoUsable { return .overriddenByRepository }
      return userValid ? .protectedFromCandidate : .none
    }
  }

  private static func formatInactiveReason(
    kind: String, name: String, repo: EntryStatusSummary?, user: EntryStatusSummary?
  ) -> String {
    if let summary = repo ?? user {
      return formatSingleInactiveReason(summary)
    }
    return "\(kind)「\(HarnessCatalogDiagnostic.safeLabel(name))」は利用できません。"
  }

  private static func formatSingleInactiveReason(_ s: EntryStatusSummary) -> String {
    let safe = HarnessCatalogDiagnostic.safeLabel(s.name)
    if s.validity == .invalid {
      let layer = s.source == .repository ? "リポジトリ層" : "ユーザー層"
      return "\(layer)の\(s.kind)「\(safe)」は定義が不正なため利用できません。"
    }
    if s.source == .repository, s.trustState == .untrusted {
      switch s.untrustedReason {
      case .storeUnavailable:
        return "リポジトリ層の\(s.kind)「\(safe)」は設定データベースが利用不可のため未信頼扱いです。"
      case .digestChanged:
        return "リポジトリ層の\(s.kind)「\(safe)」は内容が変更されたため再信頼が必要です。"
      case .notRecorded, .none:
        return "リポジトリ層の\(s.kind)「\(safe)」は未信頼のため利用できません。"
      }
    }
    return "\(s.kind)「\(safe)」は利用できません。"
  }

  private static func firstIncomplete(repo: Bool, user: Bool) -> HarnessRoleSource? {
    repo ? .repository : (user ? .user : nil)
  }
}
