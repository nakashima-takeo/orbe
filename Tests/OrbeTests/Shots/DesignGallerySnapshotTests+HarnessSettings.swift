import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// TopBar 設定歯車・セクション見出し付き設定パレット root・ハーネス設定 3 サブパレットの gallery。
extension DesignGallerySnapshotTests {
  func renderHarnessSettingsSnapshots(dir: URL) throws {
    try renderTopBarSettingsGearSnapshots(dir: dir)
    try renderHarnessSettingsRootAndSubpalettes(dir: dir)
  }

  private func renderTopBarSettingsGearSnapshots(dir: URL) throws {
    let size = NSSize(width: 640, height: 520)
    let status = StatusRowModel()
    status.workspace = "orbe-core"
    status.location = [.dim("~/dev/orbe")]
    status.strip = TabStrip(
      titles: ["src/settings", "harness", "tests"],
      glyphs: [.working, .waiting, .done])
    status.selection = .tab(0)
    status.rollup = [("working", 1), ("waiting", 1), ("done", 2)]

    let l10n = LocalizationStore(language: .ja)
    func band(windowIsMain: Bool) -> some View {
      ZStack(alignment: .top) {
        BackgroundGlow()
        StatusRowView(model: status).frame(width: size.width, height: Chrome.barHeight)
      }
      .frame(width: size.width, height: size.height, alignment: .top)
      .environment(\.windowIsMain, windowIsMain)
      .environment(\.localization, l10n)
    }

    try writePNG(
      band(windowIsMain: true), size: size, name: "statusrow_settings_gear.png", dir: dir)
    try writePNG(
      band(windowIsMain: false), size: size, name: "statusrow_settings_gear_inactive.png", dir: dir)
  }

  private func renderHarnessSettingsRootAndSubpalettes(dir: URL) throws {
    let fixtureRoot = TestScratch.caseDir.appendingPathComponent(
      "harness-gallery-\(UUID().uuidString)", isDirectory: true)
    let repoDir = fixtureRoot.appendingPathComponent("orbe-demo", isDirectory: true)
    let nonGitDir = fixtureRoot.appendingPathComponent("scratch-notes", isDirectory: true)
    let userRoot = fixtureRoot.appendingPathComponent("user-home", isDirectory: true)
    let dbDir = fixtureRoot.appendingPathComponent("config-db", isDirectory: true)
    try prepareHarnessGalleryFixture(
      repoDir: repoDir, nonGitDir: nonGitDir, userRoot: userRoot, dbDir: dbDir)

    let configStore = HarnessConfigStore.open(folder: dbDir)
    defer { configStore.close() }
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let nonGitTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: nonGitDir.path))
    let workspaceId = UUID()
    try seedHarnessGalleryConfig(
      store: configStore, repoTarget: repoTarget, workspaceId: workspaceId)

    let gitContext = HarnessSettingsContext(
      configStore: configStore, workspaceId: workspaceId, workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: repoTarget,
      effectiveHarnessDefaultAgent: .claude, userRoot: userRoot)
    let nonGitContext = HarnessSettingsContext(
      configStore: configStore, workspaceId: workspaceId, workspaceName: "notes",
      workspaceRootPath: nonGitDir.path, tabCwd: nonGitDir.path, repositoryTarget: nonGitTarget,
      effectiveHarnessDefaultAgent: .claude, userRoot: userRoot)

    let l10n = LocalizationStore(language: .ja)
    let rootStage = NSSize(width: 500, height: 520)
    let rootPalette = makeHarnessPalette(context: gitContext)
    rootPalette.render.selected =
      rootPalette.rootRowIndex(for: .subpalette(.harnessPromptPreview)) ?? 0
    try writePNG(
      paletteSnapshot(rootPalette.render, canvas: rootStage).environment(\.localization, l10n),
      size: rootStage,
      name: "palette_settings_root_harness.png", dir: dir)

    try renderHarnessInstructionsGallery(
      gitContext: gitContext, nonGitContext: nonGitContext, dir: dir)
    try renderHarnessSharedRulesGallery(context: gitContext, dir: dir)
    try renderHarnessPromptPreviewGallery(context: gitContext, dir: dir)
  }

  private func renderHarnessInstructionsGallery(
    gitContext: HarnessSettingsContext,
    nonGitContext: HarnessSettingsContext,
    dir: URL
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let stage = NSSize(width: 520, height: 460)

    let editable = makeHarnessPalette(context: gitContext)
    editable.openSubpalette(.harnessInstructions)
    try writePNG(
      paletteSnapshot(editable.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_instructions_git.png", dir: dir)

    let nonGit = makeHarnessPalette(context: nonGitContext)
    nonGit.openSubpalette(.harnessInstructions)
    nonGit.render.onTapSegment(0)
    try writePNG(
      paletteSnapshot(nonGit.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_instructions_nongit.png", dir: dir)

    let oversized = makeHarnessPalette(context: gitContext)
    oversized.openSubpalette(.harnessInstructions)
    if let ctrl = oversized.activeSubpalette as? HarnessInstructionsSubpaletteController {
      ctrl.editor.currentDraft = String(repeating: "a", count: HarnessInstructionText.maxBytes + 64)
    }
    try writePNG(
      paletteSnapshot(oversized.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_instructions_error.png", dir: dir)

    let unavailableStore = HarnessConfigStore(opening: .refused("locked by another process"))
    let unavailableContext = HarnessSettingsContext(
      configStore: unavailableStore, workspaceId: gitContext.workspaceId,
      workspaceName: gitContext.workspaceName, workspaceRootPath: gitContext.workspaceRootPath,
      tabCwd: gitContext.tabCwd, repositoryTarget: gitContext.repositoryTarget,
      effectiveHarnessDefaultAgent: .claude, userRoot: gitContext.userRoot)
    let unavailable = makeHarnessPalette(context: unavailableContext)
    unavailable.openSubpalette(.harnessInstructions)
    try writePNG(
      paletteSnapshot(unavailable.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_instructions_db_unavailable.png", dir: dir)
  }

  private func renderHarnessSharedRulesGallery(
    context: HarnessSettingsContext, dir: URL
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let stage = NSSize(width: 520, height: 500)

    let overview = makeHarnessPalette(context: context)
    overview.openSubpalette(.harnessSharedRules)
    try writePNG(
      paletteSnapshot(overview.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_shared_overview.png", dir: dir)

    let detail = makeHarnessPalette(context: context)
    detail.openSubpalette(.harnessSharedRules)
    if let ctrl = detail.activeSubpalette as? HarnessSharedRulesSubpaletteController,
      let agentsStatus = ctrl.overviewRows.firstIndex(of: .fileStatus(.agentsMd))
    {
      detail.render.selected = agentsStatus
      detail.render.onActivate()
    }
    try writePNG(
      paletteSnapshot(detail.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_shared_detail.png", dir: dir)
  }

  private func renderHarnessPromptPreviewGallery(
    context: HarnessSettingsContext, dir: URL
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let stage = NSSize(width: 540, height: 540)
    let preview = makeHarnessPalette(context: context)
    preview.openSubpalette(.harnessPromptPreview)
    try writePNG(
      paletteSnapshot(preview.render, canvas: stage).environment(\.localization, l10n),
      size: stage,
      name: "palette_settings_harness_prompt_preview.png", dir: dir)
  }

  private func prepareHarnessGalleryFixture(
    repoDir: URL, nonGitDir: URL, userRoot: URL, dbDir: URL
  ) throws {
    let fm = FileManager.default
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: nonGitDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)
    let rolesDir = userRoot.appendingPathComponent("roles", isDirectory: true)
    let skillsDir = userRoot.appendingPathComponent("skills/lint-check", isDirectory: true)
    try fm.createDirectory(at: rolesDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)

    let claudeMd = "# CLAUDE.md\n\n- 設計の一貫性と最小差分を優先する。\n- 変更後は lint とテストを通す。\n"
    let agentsMd = "# AGENTS.md\n\n- レビュー指摘には根拠と再現手順を添える。\n"
    try claudeMd.write(
      to: repoDir.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
    try agentsMd.write(
      to: repoDir.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)

    let roleMd = """
      ---
      description: コードレビュー担当の役割
      allowed-skills:
        - lint-check
      ---
      差分を精査し、欠陥と根拠を簡潔に報告してください。
      """
    try roleMd.write(
      to: rolesDir.appendingPathComponent("reviewer.md"), atomically: true, encoding: .utf8)
    let skillMd = """
      ---
      name: lint-check
      description: フォーマットと静的解析を実行
      ---
      swift format と swiftlint を実行して違反を確認します。
      """
    try skillMd.write(
      to: skillsDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
  }

  private func seedHarnessGalleryConfig(
    store: HarnessConfigStore, repoTarget: HarnessRepositoryTarget, workspaceId: UUID
  ) throws {
    if let commonDir = repoTarget.gitCommonDir {
      try store.setInstruction(
        "変更は既存設計に合わせ、不要な互換シムを残さない。\nテストは直列で実行する。",
        scope: .repository(commonDir))
    }
    try store.setInstruction("日本語で簡潔に報告する。", scope: .global)
    try store.setInstruction("u10 設定パレット作業用メモ。", scope: .workspace(workspaceId))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .agentsMd, agent: .claude, scope: .global)
    let initial = HarnessSharedInstructionLoader.loadAll(
      target: repoTarget, config: store.snapshot())
    if let claudeDigest = initial.entries.first(where: { $0.file == .claudeMd })?.digestSHA256 {
      try store.setTrust(
        scope: repoTarget.scope, kind: .instructionFile,
        name: HarnessSharedInstructionFile.claudeMd.rawValue,
        digestSHA256: claudeDigest)
    }
  }

  private func makeHarnessPalette(context: HarnessSettingsContext) -> SettingsPaletteModel {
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
