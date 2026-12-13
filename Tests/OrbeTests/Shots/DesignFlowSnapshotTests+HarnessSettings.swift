import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス設定 3 サブパレット（ローカル指示・チーム共有ルール・合成プレビュー）の flow。
extension DesignFlowSnapshotTests {
  func testSettingsPaletteHarnessInstructions() throws {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "flow-harness-inst-\(UUID().uuidString)", isDirectory: true)
    let repoDir = rootDir.appendingPathComponent("orbe-repo", isDirectory: true)
    let nonGitDir = rootDir.appendingPathComponent("notes-folder", isDirectory: true)
    let dbDir = rootDir.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: nonGitDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)

    let configStore = HarnessConfigStore.open(folder: dbDir)
    defer { configStore.close() }
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let nonGitTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: nonGitDir.path))
    let workspaceId = UUID()
    var pendingSave: (@MainActor () -> Void)?

    let gitContext = HarnessSettingsContext(
      configStore: configStore, workspaceId: workspaceId, workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: repoTarget,
      effectiveHarnessDefaultAgent: .claude, userRoot: rootDir,
      scheduleDebounce: { _, action in
        pendingSave = action
        return { pendingSave = nil }
      })
    let nonGitContext = HarnessSettingsContext(
      configStore: configStore, workspaceId: workspaceId, workspaceName: "notes",
      workspaceRootPath: nonGitDir.path, tabCwd: nonGitDir.path, repositoryTarget: nonGitTarget,
      effectiveHarnessDefaultAgent: .claude, userRoot: rootDir)

    let settings = makeHarnessFlowPalette(context: gitContext)
    let nonGitSettings = makeHarnessFlowPalette(context: nonGitContext)
    var currentRender = settings.render
    let stage = NSSize(width: 520, height: 460)
    let entryIdx = try XCTUnwrap(settings.rootRowIndex(for: .subpalette(.harnessInstructions)))

    try flow(
      "settings_palette_harness_instructions", size: stage,
      render: { jaPaletteSnapshot(currentRender, canvas: stage) },
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("open_repo", { settings.render.onActivate() }),
        (
          "edit_and_save",
          {
            if let ctrl = settings.activeSubpalette as? HarnessInstructionsSubpaletteController {
              ctrl.editor.currentDraft = "設計を先に固め、変更は最小限にする。\nテストを直列で実行する。"
            }
            pendingSave?()
          }
        ),
        ("tab_workspace", { _ = settings.render.onTab() }),
        ("tab_global", { _ = settings.render.onTab() }),
        (
          "nongit_notice",
          {
            nonGitSettings.openSubpalette(.harnessInstructions)
            nonGitSettings.render.onTapSegment(0)
            currentRender = nonGitSettings.render
          }
        ),
      ])
  }

  func testSettingsPaletteHarnessSharedRules() throws {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "flow-harness-shared-\(UUID().uuidString)", isDirectory: true)
    let repoDir = rootDir.appendingPathComponent("orbe-repo", isDirectory: true)
    let dbDir = rootDir.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
    try "# CLAUDE.md\n\nテストと lint を必ず通す。\n".write(
      to: repoDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)

    let configStore = HarnessConfigStore.open(folder: dbDir)
    defer { configStore.close() }
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let context = HarnessSettingsContext(
      configStore: configStore, workspaceId: UUID(), workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: repoTarget,
      effectiveHarnessDefaultAgent: .claude, userRoot: rootDir)

    let settings = makeHarnessFlowPalette(context: context)
    let stage = NSSize(width: 520, height: 500)
    let entryIdx = try XCTUnwrap(settings.rootRowIndex(for: .subpalette(.harnessSharedRules)))

    try flow(
      "settings_palette_harness_shared_rules", size: stage,
      render: { jaPaletteSnapshot(settings.render, canvas: stage) },
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("overview_global", { settings.render.onActivate() }),
        (
          "toggle_append",
          {
            self.activateSharedRuleRow(.cliPolicy(file: .claudeMd, agent: .claude), in: settings)
          }
        ),
        ("detail_untrusted", { self.activateSharedRuleRow(.fileStatus(.claudeMd), in: settings) }),
        ("detail_trusted", { settings.render.onActivate() }),
        (
          "tab_repository",
          {
            settings.render.onLeft()
            _ = settings.render.onTab()
          }
        ),
        (
          "repo_override",
          {
            self.activateSharedRuleRow(.cliPolicy(file: .claudeMd, agent: .claude), in: settings)
          }
        ),
        ("repo_reset", { settings.render.onDelete() }),
      ])
  }

  private func activateSharedRuleRow(
    _ targetRow: HarnessSharedRuleRows.RowKind,
    in settings: SettingsPaletteModel
  ) {
    guard let ctrl = settings.activeSubpalette as? HarnessSharedRulesSubpaletteController,
      let index = ctrl.overviewRows.firstIndex(of: targetRow)
    else { return }
    settings.render.selected = index
    settings.render.onActivate()
  }

  func testSettingsPaletteHarnessPromptPreview() throws {
    let rootDir = TestScratch.caseDir.appendingPathComponent(
      "flow-harness-preview-\(UUID().uuidString)", isDirectory: true)
    let repoDir = rootDir.appendingPathComponent("orbe-repo", isDirectory: true)
    let userRoot = rootDir.appendingPathComponent("user-home", isDirectory: true)
    let dbDir = rootDir.appendingPathComponent("db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(
      at: userRoot.appendingPathComponent("roles", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
    let roleMd = """
      ---
      description: 実装レビュー担当
      ---
      設計上の問題点を優先して指摘してください。
      """
    try roleMd.write(
      to: userRoot.appendingPathComponent("roles/reviewer.md"), atomically: true, encoding: .utf8)

    let configStore = HarnessConfigStore.open(folder: dbDir)
    defer { configStore.close() }
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    if let commonDir = repoTarget.gitCommonDir {
      try configStore.setInstruction("最小差分で実装する。", scope: .repository(commonDir))
    }
    try configStore.setInstruction("日本語で応答する。", scope: .global)

    let context = HarnessSettingsContext(
      configStore: configStore, workspaceId: UUID(), workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: repoTarget,
      effectiveHarnessDefaultAgent: .claude, userRoot: userRoot)

    let settings = makeHarnessFlowPalette(context: context)
    let stage = NSSize(width: 540, height: 540)
    let entryIdx = try XCTUnwrap(settings.rootRowIndex(for: .subpalette(.harnessPromptPreview)))

    try flow(
      "settings_palette_harness_prompt_preview", size: stage,
      render: { jaPaletteSnapshot(settings.render, canvas: stage) },
      steps: [
        ("root", { settings.render.selected = entryIdx }),
        ("claude_root", { settings.render.onActivate() }),
        ("tab_codex", { _ = settings.render.onTab() }),
        (
          "role_selected",
          {
            if let ctrl = settings.activeSubpalette as? HarnessPromptPreviewSubpaletteController,
              let firstRole = ctrl.previewModel.availableRoles.first
            {
              ctrl.previewModel.selectTarget(.role(firstRole.identity))
            }
          }
        ),
      ])
  }

  private func jaPaletteSnapshot(_ model: PaletteModel, canvas: NSSize) -> some View {
    paletteSnapshot(model, canvas: canvas).environment(
      \.localization, LocalizationStore(language: .ja))
  }

  private func makeHarnessFlowPalette(context: HarnessSettingsContext) -> SettingsPaletteModel {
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
