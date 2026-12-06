import Darwin
import Foundation

/// `harness/adapters/` の永続管理・原子的交換・FD 相対安全削除。
/// `harness/conversations/`（`StateDatabase` 管轄）の兄弟に配置し、DB 破損退避の影響外に置く。
enum HarnessAdapterPersistence {
  static let stagingDirectoryName = ".staging"
  static let manifestFileName = "manifest.json"
  static let payloadDirectoryName = "payload"
  static let installDirectoryName = "install"
  static let supportedPlatform = "darwin-aarch64"

  /// テスト専用 seam。`TestIsolation.beginCase()` が `caseDir/harness/adapters` へ無条件設定する。
  nonisolated(unsafe) static var folderOverride: URL?

  static var folder: URL? {
    if let override = folderOverride { return override }
    return StateDir.base()?
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("adapters", isDirectory: true)
  }

  /// 親 `harness/` の `lstat` 検査は本番既定経路のみ行い、DI パス（`/tmp/...` 等）での誤拒否を避ける。
  struct RootLocation: Sendable {
    let url: URL
    let checkParentHarnessDir: Bool
  }

  struct VerifiedManagedAdapter: Equatable, Sendable {
    let manifest: HarnessManagedAdapterManifest
    let realTargetPath: String
  }

  enum ManagedLookup: Equatable, Sendable {
    case notInstalled
    case installed(VerifiedManagedAdapter)
    case unsafePath(String)
    case corrupt(HarnessAdapterError)
  }

  struct StagingJob: Sendable {
    let jobName: String
    let jobDir: URL
    let installDir: URL
    let payloadDir: URL
    let manifestURL: URL
  }

  enum DirState {
    case absent
    case realDirectory
    case unsafe(String)
  }

  static func resolveRootLocation(customProvider: (() -> URL?)? = nil) -> RootLocation? {
    if let customProvider {
      guard let url = customProvider() else { return nil }
      return RootLocation(url: url, checkParentHarnessDir: false)
    }
    if let override = folderOverride {
      return RootLocation(url: override, checkParentHarnessDir: false)
    }
    guard
      let url = StateDir.base()?
        .appendingPathComponent("harness", isDirectory: true)
        .appendingPathComponent("adapters", isDirectory: true)
    else { return nil }
    return RootLocation(url: url, checkParentHarnessDir: true)
  }

  static func writeManifest(_ manifest: HarnessManagedAdapterManifest, to url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(manifest)
    try data.write(to: url, options: .atomic)
  }

  static func createStagingJob(
    for kind: HarnessAgentKind,
    in root: RootLocation
  ) throws -> StagingJob {
    let rootFD = try openOrCreateAdaptersRoot(root)
    defer { Darwin.close(rootFD) }
    let stagingFD = try openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    defer { Darwin.close(stagingFD) }

    let jobName = "\(kind.rawValue)-\(UUID().uuidString)"
    let jobFD = try createExclusiveSubdir(parentFD: stagingFD, name: jobName)
    defer { Darwin.close(jobFD) }
    let installFD = try createExclusiveSubdir(parentFD: jobFD, name: installDirectoryName)
    defer { Darwin.close(installFD) }
    let payloadFD = try createExclusiveSubdir(parentFD: installFD, name: payloadDirectoryName)
    Darwin.close(payloadFD)

    let jobDir = root.url
      .appendingPathComponent(stagingDirectoryName, isDirectory: true)
      .appendingPathComponent(jobName, isDirectory: true)
    let installDir = jobDir.appendingPathComponent(installDirectoryName, isDirectory: true)
    let payloadDir = installDir.appendingPathComponent(payloadDirectoryName, isDirectory: true)
    return StagingJob(
      jobName: jobName,
      jobDir: jobDir,
      installDir: installDir,
      payloadDir: payloadDir,
      manifestURL: installDir.appendingPathComponent(manifestFileName)
    )
  }

  /// `renameatx_np` で交換と旧版削除を分離する。交換成功後の旧版削除失敗はログのみ残して成功を返す。
  static func activateStaging(
    _ job: StagingJob,
    for kind: HarnessAgentKind,
    in root: RootLocation
  ) throws {
    try Task.checkCancellation()
    let rootFD = try openExistingAdaptersRoot(root)
    defer { Darwin.close(rootFD) }
    let stagingFD = try openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    defer { Darwin.close(stagingFD) }
    let jobFD = try openExistingSubdir(parentFD: stagingFD, name: job.jobName)
    defer { Darwin.close(jobFD) }

    var st = stat()
    let statRC = fstatat(rootFD, kind.rawValue, &st, AT_SYMLINK_NOFOLLOW)
    if statRC != 0 {
      guard errno == ENOENT else {
        throw HarnessAdapterError.ioFailure(
          "\(kind.rawValue) の確認に失敗しました（\(String(cString: strerror(errno)))）")
      }
      try placeNewAdapter(jobFD: jobFD, rootFD: rootFD, name: kind.rawValue)
    } else if (st.st_mode & S_IFMT) == S_IFDIR {
      try swapExistingAdapter(jobFD: jobFD, rootFD: rootFD, name: kind.rawValue)
    } else {
      throw HarnessAdapterError.unsafeManagedPath("\(kind.rawValue) が実ディレクトリではありません")
    }

    do {
      try removeTreeRelative(parentFD: stagingFD, name: job.jobName)
    } catch {
      NSLog("%@", "HarnessAdapterPersistence: 旧版 staging の削除に失敗しました: \(error.localizedDescription)")
    }
  }

  static func removeStagingJob(_ job: StagingJob, in root: RootLocation) {
    guard let rootFD = try? openExistingAdaptersRoot(root) else { return }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    do {
      try removeTreeRelative(parentFD: stagingFD, name: job.jobName)
    } catch {
      NSLog("%@", "HarnessAdapterPersistence: staging の後片付けに失敗しました: \(error.localizedDescription)")
    }
  }

  static func cleanupOrphanStaging(
    for kind: HarnessAgentKind,
    in root: RootLocation,
    excluding activeJobName: String? = nil
  ) {
    guard let rootFD = try? openExistingAdaptersRoot(root) else { return }
    defer { Darwin.close(rootFD) }
    guard let stagingFD = try? openExistingSubdir(parentFD: rootFD, name: stagingDirectoryName)
    else { return }
    defer { Darwin.close(stagingFD) }
    guard let names = try? HarnessAdapterPathValidator.listDirectoryNames(dirFD: stagingFD) else {
      return
    }
    let jobPrefix = "\(kind.rawValue)-"
    let trashPrefix = "trash-\(kind.rawValue)-"
    for name in names where name != activeJobName {
      guard name.hasPrefix(jobPrefix) || name.hasPrefix(trashPrefix) else { continue }
      do {
        try removeTreeRelative(parentFD: stagingFD, name: name)
      } catch {
        NSLog(
          "%@",
          "HarnessAdapterPersistence: 孤立 staging（\(name)）の削除に失敗しました: \(error.localizedDescription)"
        )
      }
    }
  }

  static func uninstall(kind: HarnessAgentKind, in root: RootLocation) throws -> Bool {
    if root.checkParentHarnessDir {
      switch inspectRealDirectoryState(at: root.url.deletingLastPathComponent().path) {
      case .absent: return false
      case .realDirectory: break
      case .unsafe(let detail): throw HarnessAdapterError.unsafeManagedPath(detail)
      }
    }
    switch inspectRealDirectoryState(at: root.url.path) {
    case .absent: return false
    case .realDirectory: break
    case .unsafe(let detail): throw HarnessAdapterError.unsafeManagedPath(detail)
    }

    let rootFD = try openExistingAdaptersRoot(root)
    defer { Darwin.close(rootFD) }

    var st = stat()
    if fstatat(rootFD, kind.rawValue, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT {
        cleanupOrphanStaging(for: kind, in: root)
        return false
      }
      throw HarnessAdapterError.ioFailure(
        "\(kind.rawValue) の確認に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard (st.st_mode & S_IFMT) == S_IFDIR else {
      throw HarnessAdapterError.unsafeManagedPath("\(kind.rawValue) が実ディレクトリではありません")
    }

    let stagingFD = try openOrCreateSubdir(parentFD: rootFD, name: stagingDirectoryName)
    defer { Darwin.close(stagingFD) }

    let trashName = "trash-\(kind.rawValue)-\(UUID().uuidString)"
    guard renameat(rootFD, kind.rawValue, stagingFD, trashName) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "\(kind.rawValue) の退避に失敗しました（\(String(cString: strerror(errno)))）")
    }

    do {
      try removeTreeRelative(parentFD: stagingFD, name: trashName)
    } catch {
      NSLog("%@", "HarnessAdapterPersistence: 退避済みアダプタの削除に失敗しました: \(error.localizedDescription)")
    }
    cleanupOrphanStaging(for: kind, in: root)
    return true
  }

  /// symlink を追従せず FD 相対で安全に再帰削除する（`0o555` 等の読取専用ディレクトリも権限を戻して除去）。
  static func removeTreeRelative(parentFD: Int32, name: String) throws {
    var st = stat()
    if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return }
      throw HarnessAdapterError.ioFailure(
        "削除対象 \(name) の属性取得に失敗しました（\(String(cString: strerror(errno)))）")
    }
    if (st.st_mode & S_IFMT) != S_IFDIR {
      if unlinkat(parentFD, name, 0) != 0, errno != ENOENT {
        throw HarnessAdapterError.ioFailure(
          "ファイル \(name) の削除に失敗しました（\(String(cString: strerror(errno)))）")
      }
      return
    }

    var dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    if dirFD < 0, errno == EACCES {
      _ = fchmodat(parentFD, name, 0o700, AT_SYMLINK_NOFOLLOW)
      dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    }
    guard dirFD >= 0 else {
      if errno == ENOENT { return }
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(name) を開けません（\(String(cString: strerror(errno)))）")
    }
    defer { Darwin.close(dirFD) }

    _ = fchmod(dirFD, 0o700)
    let children = try HarnessAdapterPathValidator.listDirectoryNames(dirFD: dirFD)
    for child in children {
      try removeTreeRelative(parentFD: dirFD, name: child)
    }
    if unlinkat(parentFD, name, AT_REMOVEDIR) != 0, errno != ENOENT {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(name) の削除に失敗しました（\(String(cString: strerror(errno)))）")
    }
  }

  static func inspectRealDirectoryState(at path: String) -> DirState {
    var st = stat()
    if lstat(path, &st) != 0 {
      if errno == ENOENT { return .absent }
      return .unsafe("パス \(path) の確認に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard (st.st_mode & S_IFMT) == S_IFDIR else {
      return .unsafe("パス \(path) が実ディレクトリではありません")
    }
    return .realDirectory
  }
}

private extension HarnessAdapterPersistence {
  static func openOrCreateAdaptersRoot(_ root: RootLocation) throws -> Int32 {
    let parentURL = root.url.deletingLastPathComponent()
    if root.checkParentHarnessDir {
      try ensureRealDirectory(at: parentURL.path)
    } else {
      try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
    }
    try ensureRealDirectory(at: root.url.path)
    return try openExistingAdaptersRoot(root)
  }

  static func ensureRealDirectory(at path: String) throws {
    if mkdir(path, 0o700) != 0, errno != EEXIST {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(path) を作成できません（\(String(cString: strerror(errno)))）")
    }
    if case .unsafe(let detail) = inspectRealDirectoryState(at: path) {
      throw HarnessAdapterError.unsafeManagedPath(detail)
    }
  }

  static func openExistingAdaptersRoot(_ root: RootLocation) throws -> Int32 {
    if root.checkParentHarnessDir,
      case .unsafe(let detail) = inspectRealDirectoryState(
        at: root.url.deletingLastPathComponent().path)
    {
      throw HarnessAdapterError.unsafeManagedPath(detail)
    }
    let fd = Darwin.open(root.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else {
      if errno == ELOOP || errno == ENOTDIR {
        throw HarnessAdapterError.unsafeManagedPath("adapters ルートが実ディレクトリではありません")
      }
      throw HarnessAdapterError.ioFailure(
        "adapters ルートを開けません（\(String(cString: strerror(errno)))）")
    }
    return fd
  }

  static func openOrCreateSubdir(parentFD: Int32, name: String) throws -> Int32 {
    if mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST {
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(name) を作成できません（\(String(cString: strerror(errno)))）")
    }
    return try openExistingSubdir(parentFD: parentFD, name: name)
  }

  static func createExclusiveSubdir(parentFD: Int32, name: String) throws -> Int32 {
    guard mkdirat(parentFD, name, 0o700) == 0 else {
      throw HarnessAdapterError.ioFailure(
        "作業ディレクトリ \(name) を作成できません（\(String(cString: strerror(errno)))）")
    }
    return try openExistingSubdir(parentFD: parentFD, name: name)
  }

  static func openExistingSubdir(parentFD: Int32, name: String) throws -> Int32 {
    let fd = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
    guard fd >= 0 else {
      if errno == ELOOP || errno == ENOTDIR {
        throw HarnessAdapterError.unsafeManagedPath("\(name) が実ディレクトリではありません")
      }
      throw HarnessAdapterError.ioFailure(
        "ディレクトリ \(name) を開けません（\(String(cString: strerror(errno)))）")
    }
    return fd
  }

  static func placeNewAdapter(jobFD: Int32, rootFD: Int32, name: String) throws {
    if renameatx_np(jobFD, installDirectoryName, rootFD, name, UInt32(RENAME_EXCL)) == 0 {
      return
    }
    if errno == ENOTSUP, renameat(jobFD, installDirectoryName, rootFD, name) == 0 {
      return
    }
    throw HarnessAdapterError.ioFailure(
      "\(name) の配置に失敗しました（\(String(cString: strerror(errno)))）")
  }

  static func swapExistingAdapter(jobFD: Int32, rootFD: Int32, name: String) throws {
    if renameatx_np(jobFD, installDirectoryName, rootFD, name, UInt32(RENAME_SWAP)) == 0 {
      return
    }
    guard errno == ENOTSUP else {
      throw HarnessAdapterError.ioFailure(
        "\(name) の原子的交換に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard renameat(rootFD, name, jobFD, "backup") == 0 else {
      throw HarnessAdapterError.ioFailure(
        "\(name) の退避に失敗しました（\(String(cString: strerror(errno)))）")
    }
    guard renameat(jobFD, installDirectoryName, rootFD, name) == 0 else {
      let code = errno
      _ = renameat(jobFD, "backup", rootFD, name)
      throw HarnessAdapterError.ioFailure(
        "\(name) の切替に失敗しました（\(String(cString: strerror(code)))）")
    }
  }
}
