import Foundation

extension HarnessCatalogResolver {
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

  private struct SkillAppendOptions {
    let isActive: Bool
    let overridesUser: Bool
    let status: HarnessOverrideStatus
    let configAvailable: Bool
    let includeFull: Bool
  }

  private struct RoleAppendOptions {
    let isActive: Bool
    let status: HarnessOverrideStatus
    let assignment: HarnessResolvedRoleAssignment
    let overridesUser: Bool
    let recordIdentityReason: Bool
    let includeFull: Bool
  }

  static func buildViews(context: ResolutionContext) -> HarnessCatalog {
    let skillViews = buildSkillViews(context: context, includeFull: true)
    let roleViews = buildRoleViews(context: context, includeFull: true)
    let input = context.input

    let full = HarnessCatalogFullView(
      repositoryTarget: input.repositoryTarget,
      isConfigAvailable: context.config.isAvailable,
      configUnavailableReason: context.config.unavailableReason,
      skills: skillViews.full,
      roles: roleViews.full,
      skippedRepositorySkills: sortedSkippedNames(from: context.repoSkills),
      skippedRepositoryRoles: sortedSkippedNames(from: context.repoRoles),
      layerDiagnostics: input.layerDiagnostics,
      userSkillsIncomplete: input.userSkillsIncomplete,
      userRolesIncomplete: input.userRolesIncomplete,
      repositorySkillsIncomplete: input.repositorySkillsIncomplete,
      repositoryRolesIncomplete: input.repositoryRolesIncomplete,
      repositorySkillsContentIncomplete: input.repositorySkillsContentIncomplete,
      repositoryRolesContentIncomplete: input.repositoryRolesContentIncomplete
    )
    let runtime = makeRuntimeView(skillViews: skillViews, roleViews: roleViews, input: input)
    return HarnessCatalog(full: full, runtime: runtime)
  }

  static func buildRuntimeView(context: ResolutionContext) -> HarnessCatalogRuntimeView {
    let skillViews = buildSkillViews(context: context, includeFull: false)
    let roleViews = buildRoleViews(context: context, includeFull: false)
    return makeRuntimeView(skillViews: skillViews, roleViews: roleViews, input: context.input)
  }

  private static func makeRuntimeView(
    skillViews: SkillViews, roleViews: RoleViews, input: HarnessRawCatalogInput
  ) -> HarnessCatalogRuntimeView {
    HarnessCatalogRuntimeView(
      skills: skillViews.runtime,
      roles: roleViews.runtime,
      rejectionIndex: HarnessCatalogRuntimeView.RejectionIndex(
        inactiveSkillReasons: skillViews.inactiveReasons,
        inactiveRoleReasons: roleViews.inactiveReasons,
        inactiveRoleIdentityReasons: roleViews.inactiveIdentityReasons,
        repositorySkillsIncomplete: input.repositorySkillsIncomplete,
        userSkillsIncomplete: input.userSkillsIncomplete,
        repositoryRolesIncomplete: input.repositoryRolesIncomplete,
        userRolesIncomplete: input.userRolesIncomplete
      )
    )
  }

  private static func buildSkillViews(
    context: ResolutionContext, includeFull: Bool
  ) -> SkillViews {
    var result = SkillViews()
    let allNames = Set(context.userSkills.keys).union(context.repoSkills.keys).sorted()
    for name in allNames {
      let repo = context.repoSkills[name]
      let user = context.userSkills[name]
      let repoEvaluated = repo?.evaluated
      let repoActive = repoEvaluated?.isUsable ?? false
      let userActive = !repoActive && (user?.isUsable ?? false)
      let hasBoth = repo != nil && user != nil

      if let repoEvaluated {
        let options = SkillAppendOptions(
          isActive: repoActive,
          overridesUser: hasBoth,
          status: overrideStatus(
            for: .repository, repoUsable: repoActive, userValid: user?.validity == .valid,
            hasBoth: hasBoth),
          configAvailable: context.config.isAvailable,
          includeFull: includeFull
        )
        appendSkill(repoEvaluated, options: options, into: &result)
      }
      if let user {
        let options = SkillAppendOptions(
          isActive: userActive,
          overridesUser: false,
          status: overrideStatus(
            for: .user, repoUsable: repoActive, userValid: user.validity == .valid,
            hasBoth: hasBoth),
          configAvailable: context.config.isAvailable,
          includeFull: includeFull
        )
        appendSkill(user, options: options, into: &result)
      }
      if !repoActive, !userActive {
        result.inactiveReasons[name] = formatInactiveReason(
          kind: "スキル", name: name,
          repo: repo?.mapEvaluated { $0.statusSummary(kind: "スキル") },
          user: user?.statusSummary(kind: "スキル"), preferUntrusted: true)
      }
    }
    return result
  }

  private static func appendSkill(
    _ entry: EvaluatedSkill,
    options: SkillAppendOptions,
    into result: inout SkillViews
  ) {
    if options.includeFull {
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
    }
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

  private static func buildRoleViews(context: ResolutionContext, includeFull: Bool) -> RoleViews {
    var result = RoleViews()
    let allNames = Set(context.userRoles.keys).union(context.repoRoles.keys).sorted()
    for name in allNames {
      let repo = context.repoRoles[name]
      let user = context.userRoles[name]
      let repoActive = repo?.evaluated?.isUsable ?? false
      let userActive = !repoActive && (user?.isUsable ?? false)
      let hasBoth = repo != nil && user != nil
      let assignment = context.config.resolveRoleAssignment(
        for: name, workspaceId: context.input.workspaceId)

      switch repo {
      case .evaluated(let entry):
        let status = overrideStatus(
          for: .repository, repoUsable: repoActive, userValid: user?.validity == .valid,
          hasBoth: hasBoth)
        let options = RoleAppendOptions(
          isActive: repoActive, status: status, assignment: assignment,
          overridesUser: hasBoth, recordIdentityReason: !repoActive, includeFull: includeFull)
        recordRoleEntry(entry, options: options, context: context, into: &result)
      case .unverified(let repoName, let reason):
        let identity = HarnessRoleIdentity(name: repoName, source: .repository)
        result.inactiveIdentityReasons[identity] = formatUnverifiedReason(
          kind: "役割", name: repoName, untrustedReason: reason)
      case nil:
        break
      }
      if let user {
        let status = overrideStatus(
          for: .user, repoUsable: repoActive, userValid: user.validity == .valid,
          hasBoth: hasBoth)
        let options = RoleAppendOptions(
          isActive: userActive, status: status, assignment: assignment,
          overridesUser: false, recordIdentityReason: !userActive && user.validity == .invalid,
          includeFull: includeFull)
        recordRoleEntry(user, options: options, context: context, into: &result)
      }
      if !repoActive, !userActive {
        result.inactiveReasons[name] = formatInactiveReason(
          kind: "役割", name: name,
          repo: repo?.mapEvaluated { $0.statusSummary(kind: "役割") },
          user: user?.statusSummary(kind: "役割"), preferUntrusted: true)
      }
    }
    return result
  }

  private static func recordRoleEntry(
    _ entry: EvaluatedRole,
    options: RoleAppendOptions,
    context: ResolutionContext,
    into result: inout RoleViews
  ) {
    let identity = HarnessRoleIdentity(name: entry.raw.name, source: entry.raw.source)
    if options.includeFull {
      let fullRefs = resolveRoleReferences(
        caller: entry, context: context, preferUntrusted: false)
      let canTrust =
        context.config.isAvailable && entry.raw.source == .repository
        && entry.trustState == .untrusted && entry.raw.digestSHA256 != nil
        && entry.validity == .valid
      result.full.append(
        HarnessRoleCatalogEntry(
          identity: identity, filePath: entry.raw.filePath, description: entry.raw.description,
          body: entry.raw.body, allowedSkillNames: entry.raw.allowedSkills,
          allowedRoleNames: entry.raw.allowedRoles, digestSHA256: entry.raw.digestSHA256,
          trustState: entry.trustState, untrustedReason: entry.untrustedReason,
          validity: entry.validity, diagnostics: entry.diagnostics, isActive: options.isActive,
          canTrust: canTrust, overrideStatus: options.status,
          resolvedSkills: fullRefs.resolvedSkills, heldSkills: fullRefs.heldSkills,
          resolvedRoles: fullRefs.resolvedRoles, heldRoles: fullRefs.heldRoles,
          assignmentResolution: options.assignment
        ))
    }
    if options.isActive, let description = entry.raw.description, let body = entry.raw.body {
      let runtimeRefs = resolveRoleReferences(
        caller: entry, context: context, preferUntrusted: true)
      result.runtime.append(
        HarnessRuntimeRole(
          definition: HarnessRoleDefinition(
            identity: identity, prompt: body, allowedSkills: entry.raw.allowedSkills,
            allowedRoles: entry.raw.allowedRoles, assignment: options.assignment.assignment
          ),
          description: description, overridesUser: options.overridesUser,
          resolvedSkills: runtimeRefs.resolvedSkills, resolvedRoles: runtimeRefs.resolvedRoles,
          heldSkills: runtimeRefs.heldSkills, heldRoles: runtimeRefs.heldRoles
        ))
    } else if options.recordIdentityReason {
      result.inactiveIdentityReasons[identity] = formatSingleInactiveReason(
        entry.statusSummary(kind: "役割"), preferUntrusted: true)
    }
  }

  private static func sortedSkippedNames<Entry>(
    from entries: [String: RepoEntry<Entry>]
  ) -> [String] {
    entries.values.compactMap { entry -> String? in
      if case .unverified(let name, _) = entry { return name }
      return nil
    }
    .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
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
}
