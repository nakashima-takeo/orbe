import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
struct HarnessPluginsTestEnv {
  let userRoot: URL
  let store: HarnessConfigStore
  let context: HarnessSettingsContext
  let palette: SettingsPaletteModel
  private var corruptible: (database: SQLiteDatabase, file: URL)?

  var target: HarnessRepositoryTarget { context.repositoryTarget! }
  var isTrusted: Bool { store.snapshot().trustBasis(of: target) != nil }

  static func make(
    resolvesTarget: Bool = true, corruptible: Bool = false, gitRunner: GitRunner = .shared,
    choosePluginFolder: @escaping () -> URL? = { nil },
    prepare: (_ userRoot: URL, _ orbe: URL) throws -> Void = { _, _ in }
  ) throws -> HarnessPluginsTestEnv {
    let base = TestScratch.caseDir.appendingPathComponent(
      "plugins-\(UUID().uuidString)", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repoRoot = base.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(
      at: repoRoot.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
    try prepare(userRoot, repoRoot.appendingPathComponent(".orbe", isDirectory: true))
    let folder = base.appendingPathComponent("db", isDirectory: true)
    var corruptibleDatabase: (database: SQLiteDatabase, file: URL)?
    let store: HarnessConfigStore
    if corruptible {
      HarnessConfigStore.open(folder: folder).close()
      let file = folder.appendingPathComponent("db.sqlite")
      let raw = try SQLiteDatabase(url: file)
      try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
      let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
      store = HarnessConfigStore(
        opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))
      corruptibleDatabase = (raw, file)
    } else {
      store = HarnessConfigStore.open(folder: folder)
    }
    for plugin in ExtensionCatalogFixture.registeredPlugins(for: userRoot) {
      try store.saveRegisteredPlugin(plugin)
    }
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      repositoryTarget: resolvesTarget
        ? try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoRoot.path)) : nil,
      pluginCoordinator: HarnessPluginCoordinator(
        configStore: store, packageUsage: HarnessPluginPackageUsage(), gitRunner: gitRunner,
        hasUsableDatabases: { store.isAvailable }),
      choosePluginFolder: choosePluginFolder, userRoot: userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: context)
    return HarnessPluginsTestEnv(
      userRoot: userRoot, store: store, context: context, palette: palette,
      corruptible: corruptibleDatabase)
  }

  func corruptDatabase() throws {
    let (database, file) = try XCTUnwrap(corruptible, "make(corruptible: true) で開く")
    let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: file)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try database.exec("PRAGMA shrink_memory;")
  }
}
