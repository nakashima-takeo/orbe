import Darwin
import Foundation

/// Orbe 専用 2 層フォルダ（`HomeFolder/{skills,roles}` と `<worktree>/.orbe/{skills,roles}`）を有界走査し、
/// `HarnessCatalogResolver` で全件ビューと実行用ビューを構築する。
enum HarnessCatalogLoader {
  struct ScannedCandidate {
    let name: String
    let nameBytes: [UInt8]
    let prefailure: HarnessFileConfinement.Failure?
  }

  struct ContainerScanResult {
    let candidates: [ScannedCandidate]
    let incomplete: Bool
    let diagnostics: [HarnessCatalogLayerDiagnostic]
  }

  private struct LoadedEntries<Entry> {
    let entries: [Entry]
    let incomplete: Bool
    let diagnostics: [HarnessCatalogLayerDiagnostic]
  }

  private struct LayerLoadResult {
    var skills: [HarnessRawSkillEntry] = []
    var roles: [HarnessRawRoleEntry] = []
    var skillsIncomplete = false
    var rolesIncomplete = false
    var diagnostics: [HarnessCatalogLayerDiagnostic] = []
  }

  @MainActor
  static func load(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    workspaceId: UUID?,
    configStore: HarnessConfigStore
  ) -> HarnessCatalog {
    load(
      userRoot: userRoot,
      repositoryPath: repositoryPath,
      workspaceId: workspaceId,
      config: configStore.snapshot()
    )
  }

  static func load(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot
  ) -> HarnessCatalog {
    guard let repositoryPath else {
      return load(
        userRoot: userRoot, repositoryTarget: nil, workspaceId: workspaceId, config: config)
    }
    guard let target = HarnessRepositoryTarget.resolve(path: repositoryPath) else {
      let userLayer = loadUserLayer(userRoot: userRoot)
      let rootDiag = HarnessCatalogLayerDiagnostic(
        source: .repository,
        kind: .root,
        path: repositoryPath,
        diagnostic: .error(.invalidEntryName, "リポジトリパスは絶対パスである必要があります。")
      )
      let input = HarnessRawCatalogInput(
        repositoryTarget: nil,
        workspaceId: workspaceId,
        userSkills: userLayer.skills,
        userRoles: userLayer.roles,
        userSkillsIncomplete: userLayer.skillsIncomplete,
        userRolesIncomplete: userLayer.rolesIncomplete,
        repositorySkillsIncomplete: true,
        repositoryRolesIncomplete: true,
        layerDiagnostics: userLayer.diagnostics + [rootDiag]
      )
      return HarnessCatalogResolver.resolve(input: input, config: config)
    }
    return load(
      userRoot: userRoot, repositoryTarget: target, workspaceId: workspaceId, config: config)
  }

  static func load(
    userRoot: URL = HomeFolder.url,
    repositoryTarget: HarnessRepositoryTarget?,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot
  ) -> HarnessCatalog {
    let userLayer = loadUserLayer(userRoot: userRoot)
    let repoLayer = repositoryTarget.map(loadRepositoryLayer) ?? LayerLoadResult()
    let input = HarnessRawCatalogInput(
      repositoryTarget: repositoryTarget,
      workspaceId: workspaceId,
      userSkills: userLayer.skills,
      userRoles: userLayer.roles,
      repositorySkills: repoLayer.skills,
      repositoryRoles: repoLayer.roles,
      userSkillsIncomplete: userLayer.skillsIncomplete,
      userRolesIncomplete: userLayer.rolesIncomplete,
      repositorySkillsIncomplete: repoLayer.skillsIncomplete,
      repositoryRolesIncomplete: repoLayer.rolesIncomplete,
      layerDiagnostics: userLayer.diagnostics + repoLayer.diagnostics
    )
    return HarnessCatalogResolver.resolve(input: input, config: config)
  }

  private static func loadUserLayer(userRoot: URL) -> LayerLoadResult {
    let rootPath = userRoot.path
    switch HarnessFileConfinement.openUserDirectory(path: rootPath) {
    case .absent:
      return LayerLoadResult()
    case .failed(let failure):
      return failedLayer(source: .user, path: rootPath, failure: failure)
    case .opened(let rootFd):
      defer { close(rootFd) }
      return loadSubdirectories(
        parentFd: rootFd,
        parentPath: rootPath,
        source: .user,
        openSub: HarnessFileConfinement.openUserSubdirectory
      )
    }
  }

  private static func loadRepositoryLayer(target: HarnessRepositoryTarget) -> LayerLoadResult {
    switch HarnessFileConfinement.openRepositoryRoot(path: target.worktreeRoot) {
    case .absent:
      return LayerLoadResult()
    case .failed(let failure):
      return failedLayer(source: .repository, path: target.worktreeRoot, failure: failure)
    case .opened(let rootFd):
      defer { close(rootFd) }
      let orbePath = (target.worktreeRoot as NSString).appendingPathComponent(".orbe")
      switch HarnessFileConfinement.openRepositorySubdirectory(parentFd: rootFd, name: ".orbe") {
      case .absent:
        return LayerLoadResult()
      case .failed(let failure):
        return failedLayer(source: .repository, path: orbePath, failure: failure)
      case .opened(let orbeFd):
        defer { close(orbeFd) }
        return loadSubdirectories(
          parentFd: orbeFd,
          parentPath: orbePath,
          source: .repository,
          openSub: HarnessFileConfinement.openRepositorySubdirectory
        )
      }
    }
  }

  private static func loadSubdirectories(
    parentFd: Int32,
    parentPath: String,
    source: HarnessRoleSource,
    openSub: (Int32, String) -> HarnessFileConfinement.DirectoryOpenOutcome
  ) -> LayerLoadResult {
    var result = LayerLoadResult()
    let skillsPath = (parentPath as NSString).appendingPathComponent("skills")
    switch openSub(parentFd, "skills") {
    case .opened(let fd):
      defer { close(fd) }
      let loaded = loadSkills(dirFd: fd, containerPath: skillsPath, source: source)
      result.skills = loaded.entries
      result.skillsIncomplete = loaded.incomplete
      result.diagnostics.append(contentsOf: loaded.diagnostics)
    case .absent:
      break
    case .failed(let failure):
      result.skillsIncomplete = true
      result.diagnostics.append(
        HarnessCatalogLayerDiagnostic(
          source: source, kind: .skills, path: skillsPath, diagnostic: .fromConfinement(failure)))
    }

    let rolesPath = (parentPath as NSString).appendingPathComponent("roles")
    switch openSub(parentFd, "roles") {
    case .opened(let fd):
      defer { close(fd) }
      let loaded = loadRoles(dirFd: fd, containerPath: rolesPath, source: source)
      result.roles = loaded.entries
      result.rolesIncomplete = loaded.incomplete
      result.diagnostics.append(contentsOf: loaded.diagnostics)
    case .absent:
      break
    case .failed(let failure):
      result.rolesIncomplete = true
      result.diagnostics.append(
        HarnessCatalogLayerDiagnostic(
          source: source, kind: .roles, path: rolesPath, diagnostic: .fromConfinement(failure)))
    }
    return result
  }

  private static func failedLayer(
    source: HarnessRoleSource, path: String, failure: HarnessFileConfinement.Failure
  ) -> LayerLoadResult {
    LayerLoadResult(
      skillsIncomplete: true,
      rolesIncomplete: true,
      diagnostics: [
        HarnessCatalogLayerDiagnostic(
          source: source, kind: .root, path: path, diagnostic: .fromConfinement(failure))
      ]
    )
  }

  private static func loadSkills(
    dirFd: Int32, containerPath: String, source: HarnessRoleSource
  ) -> LoadedEntries<HarnessRawSkillEntry> {
    let scan = scanContainer(
      dirFd: dirFd, containerPath: containerPath, source: source, kind: .skills)
    let entries = scan.candidates.map { candidate -> HarnessRawSkillEntry in
      let dirPath = (containerPath as NSString).appendingPathComponent(candidate.name)
      let filePath = (dirPath as NSString).appendingPathComponent("SKILL.md")
      if let failure = candidate.prefailure {
        return HarnessRawSkillEntry(
          name: candidate.name, source: source, directoryPath: dirPath, filePath: filePath,
          description: nil, body: nil, digestSHA256: nil,
          diagnostics: [.fromConfinement(failure)])
      }
      return readAndParseSkill(
        dirFd: dirFd, name: candidate.name, source: source, dirPath: dirPath, filePath: filePath)
    }
    return LoadedEntries(
      entries: entries, incomplete: scan.incomplete, diagnostics: scan.diagnostics)
  }

  private static func readAndParseSkill(
    dirFd: Int32, name: String, source: HarnessRoleSource, dirPath: String, filePath: String
  ) -> HarnessRawSkillEntry {
    do {
      let data: Data
      let digest: String?
      switch source {
      case .repository:
        let read = try HarnessFileConfinement.readRepositorySkill(
          skillsDirFd: dirFd, directoryName: name)
        data = read.skillMarkdownData
        digest = read.digestSHA256
      case .user:
        data = try HarnessFileConfinement.readUserSkillMarkdown(
          skillsDirFd: dirFd, directoryName: name)
        digest = nil
      }
      let parsed = HarnessFrontmatterParser.parseSkill(data: data, expectedName: name)
      return HarnessRawSkillEntry(
        name: name, source: source, directoryPath: dirPath, filePath: filePath,
        description: parsed.value?.description, body: parsed.value?.body,
        digestSHA256: digest, diagnostics: parsed.diagnostics)
    } catch let failure as HarnessFileConfinement.Failure {
      return HarnessRawSkillEntry(
        name: name, source: source, directoryPath: dirPath, filePath: filePath,
        description: nil, body: nil, digestSHA256: nil,
        diagnostics: [.fromConfinement(failure)])
    } catch {
      return HarnessRawSkillEntry(
        name: name, source: source, directoryPath: dirPath, filePath: filePath,
        description: nil, body: nil, digestSHA256: nil,
        diagnostics: [.fromConfinement(.unreadable)])
    }
  }

  private static func loadRoles(
    dirFd: Int32, containerPath: String, source: HarnessRoleSource
  ) -> LoadedEntries<HarnessRawRoleEntry> {
    let scan = scanContainer(
      dirFd: dirFd, containerPath: containerPath, source: source, kind: .roles)
    let entries = scan.candidates.map { candidate -> HarnessRawRoleEntry in
      let filePath = (containerPath as NSString).appendingPathComponent(candidate.name)
      let roleName = String(candidate.name.dropLast(3))
      if let failure = candidate.prefailure {
        return HarnessRawRoleEntry(
          name: roleName, source: source, filePath: filePath,
          description: nil, body: nil, allowedSkills: [], allowedRoles: [],
          digestSHA256: nil, diagnostics: [.fromConfinement(failure)])
      }
      return readAndParseRole(
        dirFd: dirFd, fileName: candidate.name, roleName: roleName,
        source: source, filePath: filePath)
    }
    return LoadedEntries(
      entries: entries, incomplete: scan.incomplete, diagnostics: scan.diagnostics)
  }

  private static func readAndParseRole(
    dirFd: Int32, fileName: String, roleName: String, source: HarnessRoleSource, filePath: String
  ) -> HarnessRawRoleEntry {
    do {
      let data: Data
      let digest: String?
      switch source {
      case .repository:
        let read = try HarnessFileConfinement.readRepositoryRole(
          rolesDirFd: dirFd, fileName: fileName)
        data = read.data
        digest = read.digestSHA256
      case .user:
        data = try HarnessFileConfinement.readUserRoleMarkdown(
          rolesDirFd: dirFd, fileName: fileName)
        digest = nil
      }
      let parsed = HarnessFrontmatterParser.parseRole(data: data, expectedName: roleName)
      return HarnessRawRoleEntry(
        name: roleName, source: source, filePath: filePath,
        description: parsed.value?.description, body: parsed.value?.body,
        allowedSkills: parsed.value?.allowedSkills ?? [],
        allowedRoles: parsed.value?.allowedRoles ?? [],
        digestSHA256: digest, diagnostics: parsed.diagnostics)
    } catch let failure as HarnessFileConfinement.Failure {
      return HarnessRawRoleEntry(
        name: roleName, source: source, filePath: filePath,
        description: nil, body: nil, allowedSkills: [], allowedRoles: [],
        digestSHA256: nil, diagnostics: [.fromConfinement(failure)])
    } catch {
      return HarnessRawRoleEntry(
        name: roleName, source: source, filePath: filePath,
        description: nil, body: nil, allowedSkills: [], allowedRoles: [],
        digestSHA256: nil, diagnostics: [.fromConfinement(.unreadable)])
    }
  }
}
