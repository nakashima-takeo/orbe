import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス スキル（信頼→入力欄挿入）と役割（信頼→担当割り当て→モデル選択→リセット）の flow。
extension DesignFlowSnapshotTests {
  func testSettingsPaletteHarnessSkills() throws {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "flow-harness-skills-\(UUID().uuidString)", isDirectory: true)
    let repoDir = rootDir.appendingPathComponent("orbe-repo", isDirectory: true)
    let userRoot = rootDir.appendingPathComponent("user-home", isDirectory: true)
    let dbDir = rootDir.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
    let skillDir = repoDir.appendingPathComponent(".orbe/skills/review-pr", isDirectory: true)
    try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
    try """
    ---
    name: review-pr
    description: PR の変更差分とテスト網羅を確認します。
    ---
    差分を読み、設計上の欠陥と根拠を簡潔に報告してください。
    """.write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

    let configStore = HarnessConfigStore.open(folder: dbDir)
    defer { configStore.close() }
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    var insertedTexts: [String] = []
    var dismissed = false

    let context = HarnessSettingsContext(
      configStore: configStore, workspaceId: UUID(), workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: repoTarget,
      userRoot: userRoot,
      canInsertIntoComposer: { true },
      insertIntoComposer: { text in
        insertedTexts.append(text)
        return true
      })

    let settings = makeCatalogFlowPalette(context: context)
    settings.onDismiss = { dismissed = true }
    let initialCatalog = context.loadFullCatalog(config: configStore.snapshot())
    settings.harnessSession?.catalogSummary.update(from: initialCatalog.full)
    let entryIdx = try XCTUnwrap(settings.rootRowIndex(for: .subpalette(.harnessSkills)))
    let stage = NSSize(width: 540, height: 520)

    try flow(
      "settings_palette_harness_skills", size: stage,
      render: { catalogJaPaletteSnapshot(settings.render, canvas: stage) },
      steps: [
        ("root_counts", { settings.render.selected = entryIdx }),
        ("skills_list", { settings.render.onActivate() }),
        ("detail_untrusted", { settings.render.onActivate() }),
        ("detail_trusted_insert", { settings.render.onActivate() }),
        (
          "insert_triggered",
          {
            settings.render.onActivate()
            XCTAssertEqual(insertedTexts, ["/review-pr "])
            XCTAssertTrue(dismissed)
          }
        ),
      ])
  }

  func testSettingsPaletteHarnessRoles() throws {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "flow-harness-roles-\(UUID().uuidString)", isDirectory: true)
    let repoDir = rootDir.appendingPathComponent("orbe-repo", isDirectory: true)
    let userRoot = rootDir.appendingPathComponent("user-home", isDirectory: true)
    let dbDir = rootDir.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
    let rolesDir = repoDir.appendingPathComponent(".orbe/roles", isDirectory: true)
    try fm.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try """
    ---
    description: 設計と境界条件の検証を担当します。
    ---
    変更の設計妥当性と境界ケースを確認してください。
    """.write(to: rolesDir.appendingPathComponent("reviewer.md"), atomically: true, encoding: .utf8)

    let configStore = HarnessConfigStore.open(folder: dbDir)
    defer { configStore.close() }
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let cachedChoice = HarnessModelChoice(
      configId: "model", currentValue: "claude-sonnet-4-5",
      options: [
        HarnessACPSelectOption(value: "claude-opus-4-6", name: "Claude Opus 4.6"),
        HarnessACPSelectOption(value: "claude-sonnet-4-5", name: "Claude Sonnet 4.5"),
      ])
    let claudeOpts = HarnessModelCatalogResolvedOptions(
      source: .cached, options: HarnessModelCatalog.sanitizeOptions(from: cachedChoice))
    let context = HarnessSettingsContext(
      configStore: configStore, workspaceId: UUID(), workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: repoTarget,
      userRoot: userRoot, resolveModelOptions: { $0 == .claude ? claudeOpts : .empty })

    let settings = makeCatalogFlowPalette(context: context)
    let entryIdx = try XCTUnwrap(settings.rootRowIndex(for: .subpalette(.harnessRoles)))
    let stage = NSSize(width: 540, height: 540)

    try flow(
      "settings_palette_harness_roles", size: stage,
      render: { catalogJaPaletteSnapshot(settings.render, canvas: stage) },
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("roles_catalog", { settings.render.onActivate() }),
        ("role_detail_untrusted", { settings.render.onActivate() }),
        ("role_detail_trusted", { settings.render.onActivate() }),
        ("assign_global_open", { settings.render.onActivate() }),
        ("assign_global_claude", { self.activateRoleAssignRow(.cli(.claude), in: settings) }),
        ("model_picker_custom", { self.openAndTypeCustomModel("claude-custom-1", in: settings) }),
        ("model_saved", { settings.render.onActivate() }),
        (
          "assign_ws_override",
          {
            _ = settings.render.onTab()
            self.activateRoleAssignRow(.cli(.codex), in: settings)
          }
        ),
        ("assign_ws_reset", { settings.render.onDelete() }),
      ])
  }

  private func activateRoleAssignRow(
    _ target: HarnessRoleAssignmentRows.AssignmentEditRowKind,
    in settings: SettingsPaletteModel
  ) {
    guard let ctrl = settings.activeSubpalette as? HarnessRolesSubpaletteController,
      let idx = ctrl.assignmentEditRows.firstIndex(of: target)
    else { return }
    settings.render.selected = idx
    settings.render.onActivate()
  }

  private func openAndTypeCustomModel(_ customId: String, in settings: SettingsPaletteModel) {
    activateRoleAssignRow(.model, in: settings)
    settings.render.query = customId
    settings.render.onQueryChange()
  }

  private func catalogJaPaletteSnapshot(_ model: PaletteModel, canvas: NSSize) -> some View {
    paletteSnapshot(model, canvas: canvas).environment(
      \.localization, LocalizationStore(language: .ja))
  }

  private func makeCatalogFlowPalette(context: HarnessSettingsContext) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.defaultAgent] = "claude"
    return SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo", "Monaco"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja),
      harnessContext: context)
  }
}
