import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「リポジトリの信頼」「プラグイン」サブパレットのテスト環境（ユーザー層・git リポジトリ・設定 DB・パレット）。
@MainActor
struct HarnessPluginsTestEnv {
  let userRoot: URL
  let repoRoot: URL
  let store: HarnessConfigStore
  let context: HarnessSettingsContext
  let palette: SettingsPaletteModel
  /// 実行中の DB 破損を再現できる接続（`make(corruptible: true)` のときだけ持つ）。
  private var corruptible: (database: SQLiteDatabase, file: URL)?

  var orbe: URL { repoRoot.appendingPathComponent(".orbe", isDirectory: true) }
  var target: HarnessRepositoryTarget { context.repositoryTarget! }

  func userPlugin(_ name: String) -> URL {
    userRoot.appendingPathComponent("plugins/\(name)", isDirectory: true)
  }

  func repoPlugin(_ name: String) -> URL {
    orbe.appendingPathComponent("plugins/\(name)", isDirectory: true)
  }

  /// `setUp` で配置を書き、パレットはその後に生成する（`make(prepare:)`）。
  /// `resolvesTarget: false` は対象リポジトリを解決できなかった開封を再現する。
  /// `corruptible: true` は `corruptDatabase()` で実行中の DB 破損を起こせる接続で開く。
  static func make(
    language: Language = .ja, resolvesTarget: Bool = true, corruptible: Bool = false,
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
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      repositoryTarget: resolvesTarget
        ? try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoRoot.path)) : nil,
      userRoot: userRoot, scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: language), harnessContext: context)
    return HarnessPluginsTestEnv(
      userRoot: userRoot, repoRoot: repoRoot, store: store, context: context, palette: palette,
      corruptible: corruptibleDatabase)
  }

  /// DB ファイルを壊す。次の書込で破損が見つかり、ストアは利用不可になる。
  func corruptDatabase() throws {
    let (database, file) = try XCTUnwrap(corruptible, "make(corruptible: true) で開く")
    let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: file)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try database.exec("PRAGMA shrink_memory;")
  }

  /// 表示中の行のうち `label` で始まる行を選ぶ。
  func select(labelPrefix: String, file: StaticString = #filePath, line: UInt = #line) throws {
    palette.render.selected = try XCTUnwrap(
      palette.render.rows.firstIndex { $0.label.hasPrefix(labelPrefix) },
      "行が見つからない: \(labelPrefix)", file: file, line: line)
  }
}
