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
  static func make(
    language: Language = .ja, resolvesTarget: Bool = true,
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
    let store = HarnessConfigStore.open(folder: base.appendingPathComponent("db"))
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "main",
      workspaceRootPath: repoRoot.path, tabCwd: repoRoot.path,
      repositoryTarget: resolvesTarget
        ? try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoRoot.path)) : nil,
      userRoot: userRoot, scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: language), harnessContext: context)
    return HarnessPluginsTestEnv(
      userRoot: userRoot, repoRoot: repoRoot, store: store, context: context, palette: palette)
  }

  /// 表示中の行のうち `label` で始まる行を選ぶ。
  func select(labelPrefix: String, file: StaticString = #filePath, line: UInt = #line) throws {
    palette.render.selected = try XCTUnwrap(
      palette.render.rows.firstIndex { $0.label.hasPrefix(labelPrefix) },
      "行が見つからない: \(labelPrefix)", file: file, line: line)
  }
}
