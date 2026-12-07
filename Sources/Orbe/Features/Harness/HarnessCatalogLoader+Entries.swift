import Foundation

extension HarnessCatalogLoader {
  static func loadSkills(_ ctx: ContainerLoadContext) -> LoadedEntries<HarnessRawSkillEntry> {
    let scan = scanContainer(
      dirFd: ctx.dirFd, containerPath: ctx.containerPath, source: ctx.source, kind: .skills)
    let ordered = orderedCandidates(scan.candidates, ctx: ctx, kind: .skill, entryName: \.name)
    var entries: [HarnessRawSkillEntry] = []
    var skipped: Set<String> = []
    var remainingBudget = HarnessFileConfinement.Limits.maxSkillLayerTotalBytes
    var hitSizeLimit = false

    for candidate in ordered {
      if remainingBudget < 0 {
        hitSizeLimit = true
        break
      }
      if shouldSkipRepositoryCandidate(name: candidate.name, kind: .skill, ctx: ctx) {
        skipped.insert(candidate.name)
        continue
      }
      let dirPath = (ctx.containerPath as NSString).appendingPathComponent(candidate.name)
      let filePath = (dirPath as NSString).appendingPathComponent("SKILL.md")
      if let failure = candidate.prefailure {
        entries.append(
          failedSkillEntry(
            name: candidate.name, source: ctx.source, dirPath: dirPath, filePath: filePath,
            diagnostics: [.fromConfinement(failure)]))
        continue
      }
      if ctx.runtimeOnly, ctx.source == .user,
        !HarnessCatalogIdentifier.isValidSkillName(candidate.name)
      {
        entries.append(
          failedSkillEntry(
            name: candidate.name, source: ctx.source, dirPath: dirPath, filePath: filePath,
            diagnostics: HarnessFrontmatterParser.validateExpectedSkillName(candidate.name)))
        continue
      }
      guard
        let entry = readAndParseSkill(
          candidate.name, ctx: ctx, dirPath: dirPath, filePath: filePath,
          remainingBudget: &remainingBudget)
      else {
        hitSizeLimit = true
        break
      }
      entries.append(entry)
      if remainingBudget < 0 {
        hitSizeLimit = true
        break
      }
    }
    return finalizeLoadedEntries(
      entries: entries, skipped: skipped, scan: scan, hitSizeLimit: hitSizeLimit, ctx: ctx)
  }

  static func loadRoles(_ ctx: ContainerLoadContext) -> LoadedEntries<HarnessRawRoleEntry> {
    let scan = scanContainer(
      dirFd: ctx.dirFd, containerPath: ctx.containerPath, source: ctx.source, kind: .roles)
    let ordered = orderedCandidates(
      scan.candidates, ctx: ctx, kind: .role, entryName: { String($0.name.dropLast(3)) })
    var entries: [HarnessRawRoleEntry] = []
    var skipped: Set<String> = []
    var remainingBudget = HarnessFileConfinement.Limits.maxRoleLayerTotalBytes
    var hitSizeLimit = false

    for candidate in ordered {
      if remainingBudget < 0 {
        hitSizeLimit = true
        break
      }
      let roleName = String(candidate.name.dropLast(3))
      if shouldSkipRepositoryCandidate(name: roleName, kind: .role, ctx: ctx) {
        skipped.insert(roleName)
        continue
      }
      let filePath = (ctx.containerPath as NSString).appendingPathComponent(candidate.name)
      if let failure = candidate.prefailure {
        entries.append(
          failedRoleEntry(
            name: roleName, source: ctx.source, filePath: filePath,
            diagnostics: [.fromConfinement(failure)]))
        continue
      }
      if ctx.runtimeOnly, ctx.source == .user, !HarnessCatalogIdentifier.isValidRoleName(roleName) {
        let label = HarnessCatalogDiagnostic.safeLabel(roleName)
        entries.append(
          failedRoleEntry(
            name: roleName, source: ctx.source, filePath: filePath,
            diagnostics: [.error(.invalidRoleName(roleName), "役割名「\(label)」が規約に違反しています。")]))
        continue
      }
      guard
        let entry = readAndParseRole(
          fileName: candidate.name, roleName: roleName, ctx: ctx, filePath: filePath,
          remainingBudget: &remainingBudget)
      else {
        hitSizeLimit = true
        break
      }
      entries.append(entry)
      if remainingBudget < 0 {
        hitSizeLimit = true
        break
      }
    }
    return finalizeLoadedEntries(
      entries: entries, skipped: skipped, scan: scan, hitSizeLimit: hitSizeLimit, ctx: ctx)
  }

  /// 全件読込のリポジトリ層では信頼済み候補を先行読込し、未信頼大容量候補による隠蔽を防ぐ。
  private static func orderedCandidates(
    _ candidates: [ScannedCandidate],
    ctx: ContainerLoadContext,
    kind: HarnessTrustTargetKind,
    entryName: (ScannedCandidate) -> String
  ) -> [ScannedCandidate] {
    guard !ctx.runtimeOnly, ctx.source == .repository, ctx.config.isAvailable, let scope = ctx.scope
    else { return candidates }
    let trusted = candidates.filter {
      ctx.config.trustedDigest(scope: scope, kind: kind, name: entryName($0)) != nil
    }
    let untrusted = candidates.filter {
      ctx.config.trustedDigest(scope: scope, kind: kind, name: entryName($0)) == nil
    }
    return trusted + untrusted
  }

  private static func shouldSkipRepositoryCandidate(
    name: String, kind: HarnessTrustTargetKind, ctx: ContainerLoadContext
  ) -> Bool {
    guard ctx.runtimeOnly, ctx.source == .repository else { return false }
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
    entries: [Entry], skipped: Set<String>, scan: ContainerScanResult,
    hitSizeLimit: Bool, ctx: ContainerLoadContext
  ) -> LoadedEntries<Entry> {
    var diagnostics = scan.diagnostics
    var incomplete = scan.incomplete
    if hitSizeLimit {
      incomplete = true
      let limitLabel = ctx.kind == .skills ? "64 MiB" : "16 MiB"
      diagnostics.append(
        HarnessCatalogLayerDiagnostic(
          source: ctx.source, kind: ctx.kind, path: ctx.containerPath,
          diagnostic: .error(
            .layerSizeLimitExceeded,
            "層の合計読み込みサイズが上限（\(limitLabel)）を超えたため読み込みを打ち切りました。")))
    }
    return LoadedEntries(
      entries: entries, skippedNames: skipped, incomplete: incomplete, diagnostics: diagnostics)
  }
}
