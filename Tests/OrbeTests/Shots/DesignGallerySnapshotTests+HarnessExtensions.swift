import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessExtensionsSnapshots(dir: URL) throws {
    let fixtureRoot = TestScratch.caseDir.appendingPathComponent(
      "harness-ext-gallery-\(UUID().uuidString)", isDirectory: true)
    let repoDir = fixtureRoot.appendingPathComponent("orbe-demo", isDirectory: true)
    let userRoot = fixtureRoot.appendingPathComponent("user-home", isDirectory: true)
    try prepareHarnessExtensionsFixture(repoDir: repoDir, userRoot: userRoot)

    let store = HarnessConfigStore.open(
      folder: fixtureRoot.appendingPathComponent("config-db", isDirectory: true))
    defer { store.close() }
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    try store.setPluginEnabled(false, for: "formatter", scope: .global)
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: UUID(), workspaceName: "orbe-dev",
      repositoryTarget: target,
      userRoot: userRoot)

    try renderExtensionRootSummary(context: context, dir: dir)
    try renderExtensionPalette(
      context: context, open: .harnessRepositoryTrust, size: NSSize(width: 560, height: 600),
      name: "palette_settings_harness_repo_trust_untrusted.png", dir: dir)
    try renderExtensionPalette(
      context: context, open: .harnessPlugins, size: NSSize(width: 560, height: 420),
      name: "palette_settings_harness_plugins_list.png", dir: dir)

    try store.setRepositoryTrust(scope: target.scope)
    try renderExtensionPalette(
      context: context, open: .harnessRepositoryTrust, size: NSSize(width: 560, height: 600),
      name: "palette_settings_harness_repo_trust_trusted.png", dir: dir)
    store.workspaceRoots = { [repoDir.path] }
    try renderExtensionPalette(
      context: context, open: .harnessRepositoryTrust, size: NSSize(width: 560, height: 600),
      name: "palette_settings_harness_repo_trust_workspace.png", dir: dir)
    store.workspaceRoots = { [] }
    try renderExtensionPalette(
      context: context, open: .harnessPlugins, size: NSSize(width: 560, height: 420),
      name: "palette_settings_harness_plugins_list_trusted.png", dir: dir)
    try renderExtensionPalette(
      context: context, open: .harnessPlugins, size: NSSize(width: 560, height: 640),
      name: "palette_settings_harness_plugin_detail.png", dir: dir
    ) { palette, ctrl in
      try Self.openPlugin("review-kit", palette: palette, ctrl: ctrl)
    }
    try renderExtensionPalette(
      context: context, open: .harnessPlugins, size: NSSize(width: 560, height: 560),
      name: "palette_settings_harness_plugin_detail_disabled.png", dir: dir
    ) { palette, ctrl in
      try Self.openPlugin("formatter", palette: palette, ctrl: ctrl)
    }
    try renderExtensionPalette(
      context: context, open: .harnessPlugins, size: NSSize(width: 520, height: 420),
      name: "palette_settings_harness_plugin_role_priority.png", dir: dir
    ) { palette, ctrl in
      try Self.openPlugin("review-kit", palette: palette, ctrl: ctrl)
      palette.render.selected = try XCTUnwrap(
        ctrl?.detailRows.firstIndex(of: .role("review-kit:reviewer")))
      palette.render.onActivate()
    }
  }

  private static func openPlugin(
    _ name: String, palette: SettingsPaletteModel, ctrl: HarnessPluginsSubpaletteController?
  ) throws {
    palette.render.selected = try XCTUnwrap(ctrl?.listRows.firstIndex(of: .plugin(name)))
    palette.render.onActivate()
  }

  private func renderExtensionRootSummary(context: HarnessSettingsContext, dir: URL) throws {
    let palette = makeExtensionPalette(context: context)
    palette.startHarnessExtensionScan()
    let index = try XCTUnwrap(palette.rootRowIndex(for: .subpalette(.harnessPlugins)))
    XCTAssertTrue(waitUntil { palette.render.rows[index].detail != nil })
    palette.render.selected = index
    let stage = NSSize(width: 500, height: 560)
    try writePNG(
      paletteSnapshot(palette.render, canvas: stage)
        .environment(\.localization, LocalizationStore(language: .ja)),
      size: stage, name: "palette_settings_root_harness_summary.png", dir: dir)
    palette.settleSubpalette()
  }

  private func renderExtensionPalette(
    context: HarnessSettingsContext, open id: SettingsSubpaletteID, size: NSSize, name: String,
    dir: URL,
    navigate: ((SettingsPaletteModel, HarnessPluginsSubpaletteController?) throws -> Void)? = nil
  ) throws {
    let palette = makeExtensionPalette(context: context)
    palette.openSubpalette(id)
    try navigate?(palette, palette.activeSubpalette as? HarnessPluginsSubpaletteController)
    try writePNG(
      paletteSnapshot(palette.render, canvas: size)
        .environment(\.localization, LocalizationStore(language: .ja)),
      size: size, name: name, dir: dir)
    palette.settleSubpalette()
  }

  private func makeExtensionPalette(context: HarnessSettingsContext) -> SettingsPaletteModel {
    SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: context)
  }

  private func prepareHarnessExtensionsFixture(repoDir: URL, userRoot: URL) throws {
    typealias Fixture = ExtensionCatalogFixture
    try FileManager.default.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    let orbe = repoDir.appendingPathComponent(".orbe", isDirectory: true)

    let kit = orbe.appendingPathComponent("plugins/review-kit", isDirectory: true)
    try Fixture.write(
      #"""
      {"name": "review-kit", "displayName": "Review Kit", "version": "1.2.0",
       "description": "差分レビューと要約をまとめたチーム共有プラグイン",
       "author": {"name": "Orbe Team"}, "license": "MIT", "keywords": ["review", "summary"]}
      """#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.roles(
      in: kit,
      #"{"reviewer": {"description": "差分を精査するレビュー担当", "instructions": "根拠を添えて指摘してください。"}}"#)
    try Fixture.executable(at: kit.appendingPathComponent("bin/docs-server"))
    try Fixture.mcp(
      in: kit,
      #"""
      {"mcpServers": {"docs": {"command": "${PLUGIN_ROOT}/bin/docs-server",
        "args": ["--port", "8080"], "env": {"DOCS_HOME": "${PLUGIN_ROOT}"}}}}
      """#)
    try Fixture.hooks(in: kit, #"{"hooks": {"SessionStart": [{"command": "/usr/bin/true"}]}}"#)
    try Fixture.skill(in: kit, "summarize", description: "変更点を短く要約する", body: "変更差分を 3 行で要約します。")

    try Fixture.write(
      #"{"name": "notes", "description": "チーム版の議事メモ整理"}"#,
      to: orbe.appendingPathComponent("plugins/notes/plugin.json"))
    try Fixture.hooks(
      in: orbe,
      #"{"hooks": {"SessionStart": [{"command": "/bin/sh", "args": ["scripts/check.sh"]}]}}"#)
    try Fixture.roles(in: orbe, #"{"triage": {"description": "不具合の\u200b切り分け担当"}}"#)

    let user = userRoot.appendingPathComponent("plugins", isDirectory: true)
    try Fixture.write(
      #"{"name": "notes", "description": "個人用の議事メモ整理"}"#,
      to: user.appendingPathComponent("notes/plugin.json"))
    let formatter = user.appendingPathComponent("formatter", isDirectory: true)
    try Fixture.roles(in: formatter, #"{"fixer": {"description": "整形の修正担当"}}"#)
    try Fixture.mcp(
      in: user.appendingPathComponent("search-tools"),
      #"{"mcpServers": {"search": {"command": "uvx", "args": ["search-mcp"]}}}"#)
    try Fixture.mcp(
      in: user.appendingPathComponent("web-search"),
      #"{"mcpServers": {"search": {"type": "http", "url": "https://mcp.example.com/search"}}}"#)
    try Fixture.write("{", to: user.appendingPathComponent("broken/plugin.json"))
  }
}
