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
    let hasSavedTrust: Bool
  }

  struct EvaluatedSkill {
    let raw: HarnessRawSkillEntry
    let trustState: HarnessTrustState
    let untrustedReason: HarnessUntrustedReason?
    let hasSavedTrust: Bool
    let isUnverified: Bool
    let validity: HarnessEntryValidity
    let diagnostics: [HarnessCatalogDiagnostic]

    var isUsable: Bool { !isUnverified && trustState == .trusted && validity == .valid }

    func statusSummary(kind: String) -> EntryStatusSummary {
      EntryStatusSummary(
        kind: kind, name: raw.name, source: raw.source,
        trustState: trustState, untrustedReason: untrustedReason,
        validity: validity, hasSavedTrust: hasSavedTrust)
    }
  }

  struct EvaluatedRole {
    let raw: HarnessRawRoleEntry
    let trustState: HarnessTrustState
    let untrustedReason: HarnessUntrustedReason?
    let hasSavedTrust: Bool
    let isUnverified: Bool
    var validity: HarnessEntryValidity
    var diagnostics: [HarnessCatalogDiagnostic]

    var isUsable: Bool { !isUnverified && trustState == .trusted && validity == .valid }

    @discardableResult
    mutating func appendValidationDiagnostic(_ diagnostic: HarnessCatalogDiagnostic) -> Bool {
      let appended = HarnessCatalogDiagnostic.appendBounded(diagnostic, into: &diagnostics)
      if diagnostic.severity == .error || !appended {
        validity = .invalid
      }
      return appended
    }

    func statusSummary(kind: String) -> EntryStatusSummary {
      EntryStatusSummary(
        kind: kind, name: raw.name, source: raw.source,
        trustState: trustState, untrustedReason: untrustedReason,
        validity: validity, hasSavedTrust: hasSavedTrust)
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

  private struct TrustEvaluation {
    let trustState: HarnessTrustState
    let untrustedReason: HarnessUntrustedReason?
    let hasSavedTrust: Bool
  }
}

extension HarnessCatalogResolver {
  static func resolve(
    input: HarnessRawCatalogInput,
    config: HarnessConfigSnapshot
  ) -> HarnessCatalog {
    var context = makeContext(
      input: input, skippedRepositorySkills: [], skippedRepositoryRoles: [], config: config)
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

  /// 実行時専用解決。未読込リポジトリ候補を専用集合で受け取り、予測循環警告と全件ビュー構築を省略する。
  static func resolveRuntime(
    input: HarnessRawCatalogInput,
    skippedRepositorySkills: Set<String>,
    skippedRepositoryRoles: Set<String>,
    config: HarnessConfigSnapshot
  ) -> HarnessCatalogRuntimeView {
    var context = makeContext(
      input: input,
      skippedRepositorySkills: skippedRepositorySkills,
      skippedRepositoryRoles: skippedRepositoryRoles,
      config: config
    )
    validateUnknownReferences(source: .user, context: &context)
    validateUnknownReferences(source: .repository, context: &context)
    resolveActiveCycles(
      userRoles: &context.userRoles,
      repoRoles: &context.repoRoles,
      repoRolesIncomplete: input.repositoryRolesIncomplete
    )
    return buildRuntimeView(context: context)
  }

  private static func makeContext(
    input: HarnessRawCatalogInput,
    skippedRepositorySkills: Set<String>,
    skippedRepositoryRoles: Set<String>,
    config: HarnessConfigSnapshot
  ) -> ResolutionContext {
    let scope = input.repositoryTarget?.scope
    var repoSkills = indexSkills(
      input.repositorySkills.map { evaluateSkill($0, scope: scope, config: config) })
    for name in skippedRepositorySkills where repoSkills[name] == nil {
      repoSkills[name] = makeUnverifiedSkill(name: name, config: config)
    }
    var repoRoles = indexRoles(
      input.repositoryRoles.map { evaluateRole($0, scope: scope, config: config) })
    for name in skippedRepositoryRoles where repoRoles[name] == nil {
      repoRoles[name] = makeUnverifiedRole(name: name, config: config)
    }
    return ResolutionContext(
      input: input,
      config: config,
      userSkills: indexSkills(
        input.userSkills.map { evaluateSkill($0, scope: scope, config: config) }),
      repoSkills: repoSkills,
      userRoles: indexRoles(input.userRoles.map { evaluateRole($0, scope: scope, config: config) }),
      repoRoles: repoRoles
    )
  }

  private static func evaluateTrust(
    _ query: TrustQuery, scope: HarnessRepositoryScope?, config: HarnessConfigSnapshot
  ) -> TrustEvaluation {
    guard query.source == .repository else {
      return TrustEvaluation(trustState: .trusted, untrustedReason: nil, hasSavedTrust: false)
    }
    guard config.isAvailable else {
      return TrustEvaluation(
        trustState: .untrusted, untrustedReason: .storeUnavailable, hasSavedTrust: false)
    }
    let saved = scope.flatMap {
      config.trustedDigest(scope: $0, kind: query.kind, name: query.name)
    }
    guard let digest = query.digest else {
      return TrustEvaluation(
        trustState: .untrusted, untrustedReason: .digestUnavailable, hasSavedTrust: saved != nil)
    }
    if let saved, digest == saved {
      return TrustEvaluation(trustState: .trusted, untrustedReason: nil, hasSavedTrust: true)
    }
    return TrustEvaluation(
      trustState: .untrusted,
      untrustedReason: saved != nil ? .digestChanged : .notRecorded,
      hasSavedTrust: saved != nil)
  }

  private static func evaluateSkill(
    _ raw: HarnessRawSkillEntry,
    scope: HarnessRepositoryScope?,
    config: HarnessConfigSnapshot
  ) -> EvaluatedSkill {
    let query = TrustQuery(
      source: raw.source, kind: .skill, name: raw.name, digest: raw.digestSHA256)
    let trust = evaluateTrust(query, scope: scope, config: config)
    let diagnostics = boundDiagnostics(raw.diagnostics)
    let hasError = diagnostics.contains { $0.severity == .error }
    let validity: HarnessEntryValidity =
      (!hasError && raw.description != nil && raw.body != nil) ? .valid : .invalid
    return EvaluatedSkill(
      raw: raw,
      trustState: trust.trustState,
      untrustedReason: trust.untrustedReason,
      hasSavedTrust: trust.hasSavedTrust,
      isUnverified: false,
      validity: validity,
      diagnostics: diagnostics
    )
  }

  private static func evaluateRole(
    _ raw: HarnessRawRoleEntry,
    scope: HarnessRepositoryScope?,
    config: HarnessConfigSnapshot
  ) -> EvaluatedRole {
    let query = TrustQuery(
      source: raw.source, kind: .role, name: raw.name, digest: raw.digestSHA256)
    let trust = evaluateTrust(query, scope: scope, config: config)
    var diagnostics = boundDiagnostics(raw.diagnostics)
    if raw.allowedRoles.contains(raw.name) {
      let safe = HarnessCatalogDiagnostic.safeLabel(raw.name)
      HarnessCatalogDiagnostic.appendBounded(
        .error(
          .roleCycle([raw.name, raw.name]),
          "役割「\(safe)」が自身を allowed-roles に含めています（自己循環）。"),
        into: &diagnostics)
    }
    let hasError = diagnostics.contains { $0.severity == .error }
    let validity: HarnessEntryValidity =
      (!hasError && raw.description != nil && raw.body != nil) ? .valid : .invalid
    return EvaluatedRole(
      raw: raw,
      trustState: trust.trustState,
      untrustedReason: trust.untrustedReason,
      hasSavedTrust: trust.hasSavedTrust,
      isUnverified: false,
      validity: validity,
      diagnostics: diagnostics
    )
  }

  private static func makeUnverifiedSkill(
    name: String, config: HarnessConfigSnapshot
  ) -> EvaluatedSkill {
    EvaluatedSkill(
      raw: HarnessRawSkillEntry(
        name: name, source: .repository, directoryPath: "", filePath: "",
        description: nil, body: nil, digestSHA256: nil, diagnostics: []),
      trustState: .untrusted,
      untrustedReason: config.isAvailable ? .notRecorded : .storeUnavailable,
      hasSavedTrust: false,
      isUnverified: true,
      validity: .valid,
      diagnostics: []
    )
  }

  private static func makeUnverifiedRole(
    name: String, config: HarnessConfigSnapshot
  ) -> EvaluatedRole {
    EvaluatedRole(
      raw: HarnessRawRoleEntry(
        name: name, source: .repository, filePath: "",
        description: nil, body: nil, allowedSkills: [], allowedRoles: [],
        digestSHA256: nil, diagnostics: []),
      trustState: .untrusted,
      untrustedReason: config.isAvailable ? .notRecorded : .storeUnavailable,
      hasSavedTrust: false,
      isUnverified: true,
      validity: .valid,
      diagnostics: []
    )
  }

  private static func boundDiagnostics(
    _ raw: [HarnessCatalogDiagnostic]
  ) -> [HarnessCatalogDiagnostic] {
    var result: [HarnessCatalogDiagnostic] = []
    result.reserveCapacity(min(raw.count, HarnessFileConfinement.Limits.maxEntryDiagnostics))
    for diag in raw where !HarnessCatalogDiagnostic.appendBounded(diag, into: &result) {
      break
    }
    return result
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
        !entry.isUnverified,
        entry.validity == .valid
      else { continue }
      if skillsComplete {
        for ref in entry.raw.allowedSkills
        where context.repoSkills[ref] == nil && context.userSkills[ref] == nil {
          let safe = HarnessCatalogDiagnostic.safeLabel(ref)
          let diag = HarnessCatalogDiagnostic.error(
            .unknownSkillReference(ref), "存在しないスキル「\(safe)」を参照しています。")
          if !entry.appendValidationDiagnostic(diag) { break }
        }
      }
      if rolesComplete {
        for ref in entry.raw.allowedRoles
        where context.repoRoles[ref] == nil && context.userRoles[ref] == nil {
          let safe = HarnessCatalogDiagnostic.safeLabel(ref)
          let diag = HarnessCatalogDiagnostic.error(
            .unknownRoleReference(ref), "存在しない役割「\(safe)」を参照しています。")
          if !entry.appendValidationDiagnostic(diag) { break }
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
