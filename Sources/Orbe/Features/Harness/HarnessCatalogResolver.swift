import Foundation

/// ファイルシステム非依存の 4 段純関数カタログリゾルバ。
/// 1) 自己検証と実効スキル確定 → 2) 未知参照検査 → 3) 反復 Tarjan SCC 循環検出 → 4) 最終参照解決と 2 ビュー構築。
enum HarnessCatalogResolver {
  struct EntryStatusSummary {
    let kind: String
    let name: String
    let source: HarnessRoleSource
    let trustState: HarnessTrustState
    let untrustedReason: HarnessUntrustedReason?
    let validity: HarnessEntryValidity
  }

  struct EvaluatedSkill {
    let raw: HarnessRawSkillEntry
    let trustState: HarnessTrustState
    let untrustedReason: HarnessUntrustedReason?
    let validity: HarnessEntryValidity
    let diagnostics: [HarnessCatalogDiagnostic]

    var isUsable: Bool { trustState == .trusted && validity == .valid }

    func statusSummary(kind: String) -> EntryStatusSummary {
      EntryStatusSummary(
        kind: kind, name: raw.name, source: raw.source,
        trustState: trustState, untrustedReason: untrustedReason, validity: validity)
    }
  }

  struct EvaluatedRole {
    let raw: HarnessRawRoleEntry
    let trustState: HarnessTrustState
    let untrustedReason: HarnessUntrustedReason?
    var validity: HarnessEntryValidity
    var diagnostics: [HarnessCatalogDiagnostic]

    var isUsable: Bool { trustState == .trusted && validity == .valid }

    func statusSummary(kind: String) -> EntryStatusSummary {
      EntryStatusSummary(
        kind: kind, name: raw.name, source: raw.source,
        trustState: trustState, untrustedReason: untrustedReason, validity: validity)
    }
  }

  struct ResolutionContext {
    let input: HarnessRawCatalogInput
    let config: HarnessConfigSnapshot
    let userSkills: [String: EvaluatedSkill]
    let repoSkills: [String: EvaluatedSkill]
    var userRoles: [String: EvaluatedRole]
    var repoRoles: [String: EvaluatedRole]
  }

  struct RoleNode: Hashable, Comparable {
    let name: String
    let source: HarnessRoleSource

    private var sourceRank: Int { source == .repository ? 0 : 1 }

    static func < (lhs: RoleNode, rhs: RoleNode) -> Bool {
      if lhs.name != rhs.name { return lhs.name < rhs.name }
      return lhs.sourceRank < rhs.sourceRank
    }
  }

  private struct TrustQuery {
    let source: HarnessRoleSource
    let kind: HarnessTrustTargetKind
    let name: String
    let digest: String?
  }

  static func resolve(
    input: HarnessRawCatalogInput,
    config: HarnessConfigSnapshot
  ) -> HarnessCatalog {
    let scope = input.repositoryTarget?.scope
    var context = ResolutionContext(
      input: input,
      config: config,
      userSkills: indexSkills(
        input.userSkills.map { evaluateSkill($0, scope: scope, config: config) }),
      repoSkills: indexSkills(
        input.repositorySkills.map { evaluateSkill($0, scope: scope, config: config) }),
      userRoles: indexRoles(input.userRoles.map { evaluateRole($0, scope: scope, config: config) }),
      repoRoles: indexRoles(
        input.repositoryRoles.map { evaluateRole($0, scope: scope, config: config) })
    )

    validateUnknownReferences(source: .user, context: &context)
    validateUnknownReferences(source: .repository, context: &context)

    resolveActiveCycles(
      userRoles: &context.userRoles,
      repoRoles: &context.repoRoles,
      repoRolesIncomplete: input.repositoryRolesIncomplete
    )
    annotatePotentialCycles(
      userRoles: context.userRoles,
      repoRoles: &context.repoRoles,
      repoRolesIncomplete: input.repositoryRolesIncomplete
    )

    return buildViews(context: context)
  }

  private static func evaluateTrust(
    _ query: TrustQuery, scope: HarnessRepositoryScope?, config: HarnessConfigSnapshot
  ) -> (HarnessTrustState, HarnessUntrustedReason?) {
    guard query.source == .repository else { return (.trusted, nil) }
    guard config.isAvailable else { return (.untrusted, .storeUnavailable) }
    let saved = scope.flatMap {
      config.trustedDigest(scope: $0, kind: query.kind, name: query.name)
    }
    if let digest = query.digest, let saved, digest == saved {
      return (.trusted, nil)
    }
    return (.untrusted, saved != nil ? .digestChanged : .notRecorded)
  }

  private static func evaluateSkill(
    _ raw: HarnessRawSkillEntry,
    scope: HarnessRepositoryScope?,
    config: HarnessConfigSnapshot
  ) -> EvaluatedSkill {
    let query = TrustQuery(
      source: raw.source, kind: .skill, name: raw.name, digest: raw.digestSHA256)
    let (trustState, untrustedReason) = evaluateTrust(query, scope: scope, config: config)
    let hasError = raw.diagnostics.contains { $0.severity == .error }
    let validity: HarnessEntryValidity =
      (!hasError && raw.description != nil && raw.body != nil) ? .valid : .invalid
    return EvaluatedSkill(
      raw: raw,
      trustState: trustState,
      untrustedReason: untrustedReason,
      validity: validity,
      diagnostics: raw.diagnostics
    )
  }

  private static func evaluateRole(
    _ raw: HarnessRawRoleEntry,
    scope: HarnessRepositoryScope?,
    config: HarnessConfigSnapshot
  ) -> EvaluatedRole {
    let query = TrustQuery(
      source: raw.source, kind: .role, name: raw.name, digest: raw.digestSHA256)
    let (trustState, untrustedReason) = evaluateTrust(query, scope: scope, config: config)
    var diagnostics = raw.diagnostics
    if raw.allowedRoles.contains(raw.name) {
      let safe = HarnessCatalogDiagnostic.safeLabel(raw.name)
      diagnostics.append(
        .error(
          .roleCycle([raw.name, raw.name]),
          "役割「\(safe)」が自身を allowed-roles に含めています（自己循環）。"))
    }
    let hasError = diagnostics.contains { $0.severity == .error }
    let validity: HarnessEntryValidity =
      (!hasError && raw.description != nil && raw.body != nil) ? .valid : .invalid
    return EvaluatedRole(
      raw: raw,
      trustState: trustState,
      untrustedReason: untrustedReason,
      validity: validity,
      diagnostics: diagnostics
    )
  }

  private static func validateUnknownReferences(
    source: HarnessRoleSource, context: inout ResolutionContext
  ) {
    let skillsComplete =
      !context.input.repositorySkillsIncomplete && !context.input.userSkillsIncomplete
    let rolesComplete =
      !context.input.repositoryRolesIncomplete && !context.input.userRolesIncomplete
    let keys = (source == .user ? context.userRoles.keys : context.repoRoles.keys).sorted()
    for name in keys {
      guard var entry = (source == .user ? context.userRoles[name] : context.repoRoles[name]),
        entry.validity == .valid
      else { continue }
      if skillsComplete {
        for ref in entry.raw.allowedSkills
        where context.repoSkills[ref] == nil && context.userSkills[ref] == nil {
          let safe = HarnessCatalogDiagnostic.safeLabel(ref)
          entry.diagnostics.append(
            .error(.unknownSkillReference(ref), "存在しないスキル「\(safe)」を参照しています。"))
          entry.validity = .invalid
        }
      }
      if rolesComplete {
        for ref in entry.raw.allowedRoles
        where context.repoRoles[ref] == nil && context.userRoles[ref] == nil {
          let safe = HarnessCatalogDiagnostic.safeLabel(ref)
          entry.diagnostics.append(
            .error(.unknownRoleReference(ref), "存在しない役割「\(safe)」を参照しています。"))
          entry.validity = .invalid
        }
      }
      if source == .user {
        context.userRoles[name] = entry
      } else {
        context.repoRoles[name] = entry
      }
    }
  }

  private static func indexSkills(_ entries: [EvaluatedSkill]) -> [String: EvaluatedSkill] {
    Dictionary(entries.map { ($0.raw.name, $0) }, uniquingKeysWith: { _, latest in latest })
  }

  private static func indexRoles(_ entries: [EvaluatedRole]) -> [String: EvaluatedRole] {
    Dictionary(entries.map { ($0.raw.name, $0) }, uniquingKeysWith: { _, latest in latest })
  }
}
