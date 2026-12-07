import Foundation

extension HarnessCatalogLoader {
  private struct BudgetTruncationState {
    var hitSizeLimit = false
    var resolutionIncomplete = false
    var skipped: Set<String> = []

    mutating func truncate(
      remaining: ArraySlice<ScannedCandidate>,
      isUntrustedRepo: Bool,
      entryName: (ScannedCandidate) -> String
    ) {
      hitSizeLimit = true
      if isUntrustedRepo {
        for candidate in remaining {
          skipped.insert(entryName(candidate))
        }
      } else {
        resolutionIncomplete = true
      }
    }
  }

  static func loadSkills(_ ctx: ContainerLoadContext) -> LoadedEntries<HarnessRawSkillEntry> {
    let scan = scanContainer(
      dirFd: ctx.dirFd, containerPath: ctx.containerPath, source: ctx.source, kind: .skills)
    let ordered = orderedCandidates(scan.candidates, ctx: ctx, kind: .skill, entryName: \.name)
    var entries: [HarnessRawSkillEntry] = []
    var remainingBudget = HarnessFileConfinement.Limits.maxSkillLayerTotalBytes
    var budget = BudgetTruncationState()

    for (index, candidate) in ordered.enumerated() {
      let isUntrustedRepo = isUntrustedRepositoryCandidate(
        name: candidate.name, kind: .skill, ctx: ctx)
      if ctx.runtimeOnly, isUntrustedRepo {
        budget.skipped.insert(candidate.name)
        continue
      }
      let dirPath = (ctx.containerPath as NSString).appendingPathComponent(candidate.name)
      let filePath = (dirPath as NSString).appendingPathComponent("SKILL.md")
      if let immediate = immediateInvalidSkillEntry(
        candidate, ctx: ctx, dirPath: dirPath, filePath: filePath)
      {
        entries.append(immediate)
        continue
      }
      guard remainingBudget >= 0,
        let entry = readAndParseSkill(
          candidate.name, ctx: ctx, dirPath: dirPath, filePath: filePath,
          remainingBudget: &remainingBudget)
      else {
        budget.truncate(
          remaining: ordered[index...], isUntrustedRepo: isUntrustedRepo, entryName: \.name)
        break
      }
      entries.append(entry)
    }
    return finalizeLoadedEntries(entries: entries, scan: scan, budget: budget, ctx: ctx)
  }

  static func loadRoles(_ ctx: ContainerLoadContext) -> LoadedEntries<HarnessRawRoleEntry> {
    let scan = scanContainer(
      dirFd: ctx.dirFd, containerPath: ctx.containerPath, source: ctx.source, kind: .roles)
    let ordered = orderedCandidates(
      scan.candidates, ctx: ctx, kind: .role, entryName: roleName(of:))
    var entries: [HarnessRawRoleEntry] = []
    var remainingBudget = HarnessFileConfinement.Limits.maxRoleLayerTotalBytes
    var budget = BudgetTruncationState()

    for (index, candidate) in ordered.enumerated() {
      let name = roleName(of: candidate)
      let isUntrustedRepo = isUntrustedRepositoryCandidate(name: name, kind: .role, ctx: ctx)
      if ctx.runtimeOnly, isUntrustedRepo {
        budget.skipped.insert(name)
        continue
      }
      let filePath = (ctx.containerPath as NSString).appendingPathComponent(candidate.name)
      if let immediate = immediateInvalidRoleEntry(
        candidate, roleName: name, ctx: ctx, filePath: filePath)
      {
        entries.append(immediate)
        continue
      }
      guard remainingBudget >= 0,
        let entry = readAndParseRole(
          fileName: candidate.name, roleName: name, ctx: ctx, filePath: filePath,
          remainingBudget: &remainingBudget)
      else {
        budget.truncate(
          remaining: ordered[index...], isUntrustedRepo: isUntrustedRepo, entryName: roleName(of:))
        break
      }
      entries.append(entry)
    }
    return finalizeLoadedEntries(entries: entries, scan: scan, budget: budget, ctx: ctx)
  }

  private static func roleName(of candidate: ScannedCandidate) -> String {
    String(candidate.name.dropLast(3))
  }

  private static func immediateInvalidSkillEntry(
    _ candidate: ScannedCandidate, ctx: ContainerLoadContext, dirPath: String, filePath: String
  ) -> HarnessRawSkillEntry? {
    if let failure = candidate.prefailure {
      return failedSkillEntry(
        name: candidate.name, source: ctx.source, dirPath: dirPath, filePath: filePath,
        diagnostics: [.fromConfinement(failure)])
    }
    if ctx.source == .user, !HarnessCatalogIdentifier.isValidSkillName(candidate.name) {
      return failedSkillEntry(
        name: candidate.name, source: ctx.source, dirPath: dirPath, filePath: filePath,
        diagnostics: HarnessFrontmatterParser.validateExpectedSkillName(candidate.name))
    }
    return nil
  }

  private static func immediateInvalidRoleEntry(
    _ candidate: ScannedCandidate, roleName: String, ctx: ContainerLoadContext, filePath: String
  ) -> HarnessRawRoleEntry? {
    if let failure = candidate.prefailure {
      return failedRoleEntry(
        name: roleName, source: ctx.source, filePath: filePath,
        diagnostics: [.fromConfinement(failure)])
    }
    if ctx.source == .user, !HarnessCatalogIdentifier.isValidRoleName(roleName) {
      let label = HarnessCatalogDiagnostic.safeLabel(roleName)
      return failedRoleEntry(
        name: roleName, source: ctx.source, filePath: filePath,
        diagnostics: [.error(.invalidRoleName(roleName), "役割名「\(label)」が規約に違反しています。")])
    }
    return nil
  }

  /// リポジトリ層では全件読込・実行時専用経路とも信頼済み候補を先行させ、読込順と予算消費を一致させる。
  private static func orderedCandidates(
    _ candidates: [ScannedCandidate],
    ctx: ContainerLoadContext,
    kind: HarnessTrustTargetKind,
    entryName: (ScannedCandidate) -> String
  ) -> [ScannedCandidate] {
    guard ctx.source == .repository, ctx.config.isAvailable, ctx.scope != nil else {
      return candidates
    }
    var trusted: [ScannedCandidate] = []
    var untrusted: [ScannedCandidate] = []
    for candidate in candidates {
      if isUntrustedRepositoryCandidate(name: entryName(candidate), kind: kind, ctx: ctx) {
        untrusted.append(candidate)
      } else {
        trusted.append(candidate)
      }
    }
    return trusted + untrusted
  }

  private static func isUntrustedRepositoryCandidate(
    name: String, kind: HarnessTrustTargetKind, ctx: ContainerLoadContext
  ) -> Bool {
    guard ctx.source == .repository else { return false }
    guard ctx.config.isAvailable, let scope = ctx.scope else { return true }
    let valid =
      kind == .skill
      ? HarnessCatalogIdentifier.isValidSkillName(name)
      : HarnessCatalogIdentifier.isValidRoleName(name)
    guard valid else { return true }
    return ctx.config.trustedDigest(scope: scope, kind: kind, name: name) == nil
  }

  private static func readAndParseSkill(
    _ name: String, ctx: ContainerLoadContext, dirPath: String, filePath: String,
    remainingBudget: inout Int
  ) -> HarnessRawSkillEntry? {
    do {
      let data: Data
      let digest: String?
      switch ctx.source {
      case .repository:
        let read = try HarnessFileConfinement.readRepositorySkill(
          skillsDirFd: ctx.dirFd, directoryName: name, remainingBudget: &remainingBudget)
        data = read.skillMarkdownData
        digest = read.digestSHA256
      case .user:
        data = try HarnessFileConfinement.readUserSkillMarkdown(
          skillsDirFd: ctx.dirFd, directoryName: name, remainingBudget: &remainingBudget)
        digest = nil
      }
      let parsed = HarnessFrontmatterParser.parseSkill(data: data, expectedName: name)
      return HarnessRawSkillEntry(
        name: name, source: ctx.source, directoryPath: dirPath, filePath: filePath,
        description: parsed.value?.description, body: parsed.value?.body,
        digestSHA256: digest, diagnostics: parsed.diagnostics)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return nil
    } catch let failure as HarnessFileConfinement.Failure {
      return failedSkillEntry(
        name: name, source: ctx.source, dirPath: dirPath, filePath: filePath,
        diagnostics: [.fromConfinement(failure)])
    } catch {
      return failedSkillEntry(
        name: name, source: ctx.source, dirPath: dirPath, filePath: filePath,
        diagnostics: [.fromConfinement(.unreadable)])
    }
  }

  private static func readAndParseRole(
    fileName: String, roleName: String, ctx: ContainerLoadContext, filePath: String,
    remainingBudget: inout Int
  ) -> HarnessRawRoleEntry? {
    do {
      let data: Data
      let digest: String?
      switch ctx.source {
      case .repository:
        let read = try HarnessFileConfinement.readRepositoryRole(
          rolesDirFd: ctx.dirFd, fileName: fileName, remainingBudget: &remainingBudget)
        data = read.data
        digest = read.digestSHA256
      case .user:
        data = try HarnessFileConfinement.readUserRoleMarkdown(
          rolesDirFd: ctx.dirFd, fileName: fileName, remainingBudget: &remainingBudget)
        digest = nil
      }
      let parsed = HarnessFrontmatterParser.parseRole(data: data, expectedName: roleName)
      return HarnessRawRoleEntry(
        name: roleName, source: ctx.source, filePath: filePath,
        description: parsed.value?.description, body: parsed.value?.body,
        allowedSkills: parsed.value?.allowedSkills ?? [],
        allowedRoles: parsed.value?.allowedRoles ?? [],
        digestSHA256: digest, diagnostics: parsed.diagnostics)
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return nil
    } catch let failure as HarnessFileConfinement.Failure {
      return failedRoleEntry(
        name: roleName, source: ctx.source, filePath: filePath,
        diagnostics: [.fromConfinement(failure)])
    } catch {
      return failedRoleEntry(
        name: roleName, source: ctx.source, filePath: filePath,
        diagnostics: [.fromConfinement(.unreadable)])
    }
  }

  private static func failedSkillEntry(
    name: String, source: HarnessRoleSource, dirPath: String, filePath: String,
    diagnostics: [HarnessCatalogDiagnostic]
  ) -> HarnessRawSkillEntry {
    HarnessRawSkillEntry(
      name: name, source: source, directoryPath: dirPath, filePath: filePath,
      description: nil, body: nil, digestSHA256: nil, diagnostics: diagnostics)
  }

  private static func failedRoleEntry(
    name: String, source: HarnessRoleSource, filePath: String,
    diagnostics: [HarnessCatalogDiagnostic]
  ) -> HarnessRawRoleEntry {
    HarnessRawRoleEntry(
      name: name, source: source, filePath: filePath,
      description: nil, body: nil, allowedSkills: [], allowedRoles: [],
      digestSHA256: nil, diagnostics: diagnostics)
  }

  private static func finalizeLoadedEntries<Entry>(
    entries: [Entry], scan: ContainerScanResult,
    budget: BudgetTruncationState, ctx: ContainerLoadContext
  ) -> LoadedEntries<Entry> {
    var diagnostics = scan.diagnostics
    if budget.hitSizeLimit {
      let limitLabel = ctx.kind == .skills ? "64 MiB" : "16 MiB"
      diagnostics.append(
        HarnessCatalogLayerDiagnostic(
          source: ctx.source, kind: ctx.kind, path: ctx.containerPath,
          diagnostic: .error(
            .layerSizeLimitExceeded,
            "層の合計読み込みサイズが上限（\(limitLabel)）を超えたため読み込みを打ち切りました。")))
    }
    return LoadedEntries(
      entries: entries,
      skippedNames: budget.skipped,
      incomplete: scan.incomplete || budget.resolutionIncomplete,
      contentIncomplete: scan.incomplete || budget.hitSizeLimit,
      diagnostics: diagnostics)
  }
}
