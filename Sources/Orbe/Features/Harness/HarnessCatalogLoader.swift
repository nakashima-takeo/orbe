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

  struct RuntimeLoadResult: Equatable, Sendable {
    let repositoryTarget: HarnessRepositoryTarget?
    let runtime: HarnessCatalogRuntimeView
  }

  struct LayerLoadResult {
    var skills: [HarnessRawSkillEntry] = []
    var roles: [HarnessRawRoleEntry] = []
    var skippedSkills: Set<String> = []
    var skippedRoles: Set<String> = []
    var skillsIncomplete = false
    var rolesIncomplete = false
    var skillsContentIncomplete = false
    var rolesContentIncomplete = false
    var diagnostics: [HarnessCatalogLayerDiagnostic] = []
  }

  struct LoadedEntries<Entry> {
    let entries: [Entry]
    let skippedNames: Set<String>
    let incomplete: Bool
    let contentIncomplete: Bool
    let diagnostics: [HarnessCatalogLayerDiagnostic]
  }

  struct ContainerLoadContext {
    let dirFd: Int32
    let containerPath: String
    let source: HarnessRoleSource
    let kind: HarnessCatalogLayerKind
    let scope: HarnessRepositoryScope?
    let config: HarnessConfigSnapshot
    let runtimeOnly: Bool
  }

  private struct SubdirRequest {
    let parentFd: Int32
    let parentPath: String
    let source: HarnessRoleSource
    let scope: HarnessRepositoryScope?
    let config: HarnessConfigSnapshot
    let runtimeOnly: Bool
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
      let userLayer = loadUserLayer(userRoot: userRoot, config: config, runtimeOnly: false)
      let input = makeInvalidRepositoryPathInput(
        repositoryPath: repositoryPath, workspaceId: workspaceId, userLayer: userLayer)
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
    let userLayer = loadUserLayer(userRoot: userRoot, config: config, runtimeOnly: false)
    let repoLayer =
      repositoryTarget.map {
        loadRepositoryLayer(target: $0, config: config, runtimeOnly: false)
      } ?? LayerLoadResult()
    let input = makeRawInput(
      repositoryTarget: repositoryTarget, workspaceId: workspaceId,
      userLayer: userLayer, repoLayer: repoLayer)
    return HarnessCatalogResolver.resolve(input: input, config: config)
  }

  /// 実行時専用経路。未信頼・DB 不可・不正名のリポジトリ候補はファイル読込を省略し名前のみ渡す。
  static func loadRuntime(
    userRoot: URL = HomeFolder.url,
    repositoryPath: String?,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot
  ) -> RuntimeLoadResult {
    guard let repositoryPath else {
      return loadRuntime(
        userRoot: userRoot, repositoryTarget: nil, workspaceId: workspaceId, config: config)
    }
    guard let target = HarnessRepositoryTarget.resolve(path: repositoryPath) else {
      let userLayer = loadUserLayer(userRoot: userRoot, config: config, runtimeOnly: true)
      let input = makeInvalidRepositoryPathInput(
        repositoryPath: repositoryPath, workspaceId: workspaceId, userLayer: userLayer)
      let runtime = HarnessCatalogResolver.resolveRuntime(input: input, config: config)
      return RuntimeLoadResult(repositoryTarget: nil, runtime: runtime)
    }
    return loadRuntime(
      userRoot: userRoot, repositoryTarget: target, workspaceId: workspaceId, config: config)
  }

  static func loadRuntime(
    userRoot: URL = HomeFolder.url,
    repositoryTarget: HarnessRepositoryTarget?,
    workspaceId: UUID?,
    config: HarnessConfigSnapshot
  ) -> RuntimeLoadResult {
    let userLayer = loadUserLayer(userRoot: userRoot, config: config, runtimeOnly: true)
    let repoLayer =
      repositoryTarget.map {
        loadRepositoryLayer(target: $0, config: config, runtimeOnly: true)
      } ?? LayerLoadResult()
    let input = makeRawInput(
      repositoryTarget: repositoryTarget, workspaceId: workspaceId,
      userLayer: userLayer, repoLayer: repoLayer)
    let runtime = HarnessCatalogResolver.resolveRuntime(input: input, config: config)
    return RuntimeLoadResult(repositoryTarget: repositoryTarget, runtime: runtime)
  }
}

extension HarnessCatalogLoader {
  private static func makeRawInput(
    repositoryTarget: HarnessRepositoryTarget?,
    workspaceId: UUID?,
    userLayer: LayerLoadResult,
    repoLayer: LayerLoadResult
  ) -> HarnessRawCatalogInput {
    HarnessRawCatalogInput(
      repositoryTarget: repositoryTarget,
      workspaceId: workspaceId,
      userSkills: userLayer.skills,
      userRoles: userLayer.roles,
      repositorySkills: repoLayer.skills,
      repositoryRoles: repoLayer.roles,
      skippedRepositorySkills: repoLayer.skippedSkills,
      skippedRepositoryRoles: repoLayer.skippedRoles,
      userSkillsIncomplete: userLayer.skillsIncomplete,
      userRolesIncomplete: userLayer.rolesIncomplete,
      repositorySkillsIncomplete: repoLayer.skillsIncomplete,
      repositoryRolesIncomplete: repoLayer.rolesIncomplete,
      repositorySkillsContentIncomplete: repoLayer.skillsContentIncomplete,
      repositoryRolesContentIncomplete: repoLayer.rolesContentIncomplete,
      layerDiagnostics: userLayer.diagnostics + repoLayer.diagnostics
    )
  }

  private static func makeInvalidRepositoryPathInput(
    repositoryPath: String, workspaceId: UUID?, userLayer: LayerLoadResult
  ) -> HarnessRawCatalogInput {
    let rootDiag = HarnessCatalogLayerDiagnostic(
      source: .repository,
      kind: .root,
      path: repositoryPath,
      diagnostic: .error(.invalidEntryName, "リポジトリパスは絶対パスである必要があります。")
    )
    return HarnessRawCatalogInput(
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
  }

  private static func loadUserLayer(
    userRoot: URL, config: HarnessConfigSnapshot, runtimeOnly: Bool
  ) -> LayerLoadResult {
    guard let rootPath = validatedUserRootPath(userRoot) else {
      return failedLayer(source: .user, path: userRoot.absoluteString, failure: .unreadable)
    }
    switch HarnessFileConfinement.openUserDirectory(path: rootPath) {
    case .absent:
      return LayerLoadResult()
    case .failed(let failure):
      return failedLayer(source: .user, path: rootPath, failure: failure)
    case .opened(let rootFd):
      defer { close(rootFd) }
      return loadSubdirectories(
        SubdirRequest(
          parentFd: rootFd, parentPath: rootPath, source: .user, scope: nil,
          config: config, runtimeOnly: runtimeOnly))
    }
  }

  private static func loadRepositoryLayer(
    target: HarnessRepositoryTarget, config: HarnessConfigSnapshot, runtimeOnly: Bool
  ) -> LayerLoadResult {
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
          SubdirRequest(
            parentFd: orbeFd, parentPath: orbePath, source: .repository, scope: target.scope,
            config: config, runtimeOnly: runtimeOnly))
      }
    }
  }

  private static func loadSubdirectories(_ req: SubdirRequest) -> LayerLoadResult {
    let openSub: (Int32, String) -> HarnessFileConfinement.DirectoryOpenOutcome =
      req.source == .repository
      ? HarnessFileConfinement.openRepositorySubdirectory
      : HarnessFileConfinement.openUserSubdirectory
    var result = LayerLoadResult()

    let skillsPath = (req.parentPath as NSString).appendingPathComponent("skills")
    switch openSub(req.parentFd, "skills") {
    case .opened(let fd):
      defer { close(fd) }
      let ctx = ContainerLoadContext(
        dirFd: fd, containerPath: skillsPath, source: req.source, kind: .skills,
        scope: req.scope, config: req.config, runtimeOnly: req.runtimeOnly)
      let loaded = loadSkills(ctx)
      result.skills = loaded.entries
      result.skippedSkills = loaded.skippedNames
      result.skillsIncomplete = loaded.incomplete
      result.skillsContentIncomplete = loaded.contentIncomplete
      result.diagnostics.append(contentsOf: loaded.diagnostics)
    case .absent:
      break
    case .failed(let failure):
      result.skillsIncomplete = true
      result.skillsContentIncomplete = true
      result.diagnostics.append(
        HarnessCatalogLayerDiagnostic(
          source: req.source, kind: .skills, path: skillsPath, diagnostic: .fromConfinement(failure)
        ))
    }

    let rolesPath = (req.parentPath as NSString).appendingPathComponent("roles")
    switch openSub(req.parentFd, "roles") {
    case .opened(let fd):
      defer { close(fd) }
      let ctx = ContainerLoadContext(
        dirFd: fd, containerPath: rolesPath, source: req.source, kind: .roles,
        scope: req.scope, config: req.config, runtimeOnly: req.runtimeOnly)
      let loaded = loadRoles(ctx)
      result.roles = loaded.entries
      result.skippedRoles = loaded.skippedNames
      result.rolesIncomplete = loaded.incomplete
      result.rolesContentIncomplete = loaded.contentIncomplete
      result.diagnostics.append(contentsOf: loaded.diagnostics)
    case .absent:
      break
    case .failed(let failure):
      result.rolesIncomplete = true
      result.rolesContentIncomplete = true
      result.diagnostics.append(
        HarnessCatalogLayerDiagnostic(
          source: req.source, kind: .roles, path: rolesPath, diagnostic: .fromConfinement(failure)))
    }
    return result
  }
}
