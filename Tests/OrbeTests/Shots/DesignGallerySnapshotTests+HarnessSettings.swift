import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignGallerySnapshotTests {
  func renderHarnessSettingsSnapshots(dir: URL) throws {
    try renderTopBarSettingsGearSnapshots(dir: dir)
    try renderHarnessSettingsRootAndSubpalettes(dir: dir)
    try renderHarnessExtensionsSnapshots(dir: dir)
    try renderHarnessPluginFormatsGallery(dir: dir)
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
    let fixture = try HarnessExtensionShotFixture.make(name: "harness-gallery")
    defer { fixture.store.close() }
    try fixture.trustRepository()
    let nonGitDir = fixture.base.appendingPathComponent("scratch-notes", isDirectory: true)
    try FileManager.default.createDirectory(at: nonGitDir, withIntermediateDirectories: true)
    let nonGitTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: nonGitDir.path))
    try seedHarnessGalleryConfig(
      store: fixture.store, repoTarget: fixture.target, workspaceId: fixture.workspaceId)

    let gitContext = fixture.context
    let nonGitContext = HarnessSettingsContext(
      configStore: fixture.store, workspaceId: fixture.workspaceId, workspaceName: "notes",
      repositoryTarget: nonGitTarget,
      userRoot: fixture.userRoot)

    let l10n = LocalizationStore(language: .ja)
    let rootStage = NSSize(width: 500, height: 520)
    let rootPalette = makeHarnessPalette(context: gitContext)
    rootPalette.startHarnessExtensionScan()
    let standaloneIndex = try XCTUnwrap(
      rootPalette.rootRowIndex(for: .subpalette(.harnessStandalone)))
    XCTAssertTrue(waitUntil { rootPalette.render.rows[standaloneIndex].detail != nil })
    rootPalette.render.selected =
      rootPalette.rootRowIndex(for: .subpalette(.harnessPromptPreview)) ?? 0
    try writePNG(
      paletteSnapshot(rootPalette.render, canvas: rootStage).environment(\.localization, l10n),
      size: rootStage,
      name: "palette_settings_root_harness.png", dir: dir)
    rootPalette.settleSubpalette()

    try renderHarnessInstructionsGallery(
      gitContext: gitContext, nonGitContext: nonGitContext, dir: dir)
    try renderHarnessSharedRulesGallery(context: gitContext, dir: dir)
    try renderHarnessPromptPreviewGallery(context: gitContext, dir: dir)
    try renderHarnessStandaloneGallery(dir: dir)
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
      workspaceName: gitContext.workspaceName, repositoryTarget: gitContext.repositoryTarget,
      userRoot: gitContext.userRoot)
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
    let fullStage = NSSize(width: 540, height: 3000)
    try writePNG(
      paletteSnapshot(preview.render, canvas: fullStage).environment(\.localization, l10n),
      size: fullStage,
      name: "palette_settings_harness_prompt_preview_full.png", dir: dir)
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
    try store.setGlobalFallbackPriority(
      [
        HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7", note: "設計・複雑な調査"),
        HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4"),
        HarnessFallbackCandidate(kind: .agy, model: "gemini-4-neon", note: "大規模コード読解"),
      ])
    let initial = HarnessSharedInstructionLoader.loadAll(
      target: repoTarget, config: store.snapshot())
    if let claudeDigest = initial.entries.first(where: { $0.file == .claudeMd })?.digestSHA256 {
      try store.setSharedInstructionTrust(
        scope: repoTarget.scope, file: .claudeMd, digestSHA256: claudeDigest)
    }
  }

  func makeHarnessPalette(
    context: HarnessSettingsContext, language: Language = .ja
  ) -> SettingsPaletteModel {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 14
    global[SettingKeys.defaultAgent] = "claude"
    return SettingsPaletteModel(
      values: ScopedSettingsValues(global: global),
      fontNames: ["Menlo", "Monaco"],
      agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: language),
      harnessContext: context)
  }
}
