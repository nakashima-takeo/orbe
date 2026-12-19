import Darwin
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// ハーネス スキル・役割カタログ・信頼制御・役割割り当て・モデル選択の gallery（Dark/Light）。
extension DesignGallerySnapshotTests {
  func renderHarnessCatalogGallerySnapshots(dir: URL) throws {
    let fixture = try makeHarnessCatalogGalleryFixture()
    defer {
      chmod(fixture.unreadableSkillDir.path, 0o755)
      fixture.configStore.close()
    }

    try renderRootCountsGallery(fixture: fixture, dir: dir)
    try renderSkillsCatalogGallery(fixture: fixture, dir: dir)
    try renderRolesCatalogGallery(fixture: fixture, dir: dir)
  }

  private struct HarnessCatalogGalleryFixture {
    let repoDir: URL
    let userRoot: URL
    let unreadableSkillDir: URL
    let configStore: HarnessConfigStore
    let context: HarnessSettingsContext
  }

  private func renderRootCountsGallery(
    fixture: HarnessCatalogGalleryFixture, dir: URL
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let stage = NSSize(width: 500, height: 520)
    let palette = makeCatalogGalleryPalette(context: fixture.context)
    let catalog = fixture.context.loadFullCatalog(config: fixture.configStore.snapshot())
    palette.harnessSession?.catalogSummary.update(from: catalog.full)
    palette.render.selected = palette.rootRowIndex(for: .subpalette(.harnessPromptPreview)) ?? 0
    try writePNG(
      paletteSnapshot(palette.render, canvas: stage).environment(\.localization, l10n),
      size: stage, name: "palette_settings_root_harness_counts.png", dir: dir)
  }

  private func renderSkillsCatalogGallery(
    fixture: HarnessCatalogGalleryFixture, dir: URL
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let listStage = NSSize(width: 540, height: 520)
    let detailStage = NSSize(width: 540, height: 560)

    let listPalette = makeCatalogGalleryPalette(context: fixture.context)
    listPalette.openSubpalette(.harnessSkills)
    try writePNG(
      paletteSnapshot(listPalette.render, canvas: listStage).environment(\.localization, l10n),
      size: listStage, name: "palette_settings_harness_skills_list.png", dir: dir)

    let untrusted = makeCatalogGalleryPalette(context: fixture.context)
    untrusted.openSubpalette(.harnessSkills)
    if let ctrl = untrusted.activeSubpalette as? HarnessSkillsSubpaletteController,
      let idx = ctrl.listRows.firstIndex(
        of: .skill(HarnessSkillIdentity(name: "lint-check", source: .repository)))
    {
      untrusted.render.selected = idx
      untrusted.render.onActivate()
    }
    try writePNG(
      paletteSnapshot(untrusted.render, canvas: detailStage).environment(\.localization, l10n),
      size: detailStage, name: "palette_settings_harness_skill_detail_untrusted.png", dir: dir)

    let trustedInsert = makeCatalogGalleryPalette(context: fixture.context)
    trustedInsert.openSubpalette(.harnessSkills)
    if let ctrl = trustedInsert.activeSubpalette as? HarnessSkillsSubpaletteController,
      let idx = ctrl.listRows.firstIndex(
        of: .skill(HarnessSkillIdentity(name: "deploy", source: .repository)))
    {
      trustedInsert.render.selected = idx
      trustedInsert.render.onActivate()
    }
    try writePNG(
      paletteSnapshot(trustedInsert.render, canvas: detailStage).environment(\.localization, l10n),
      size: detailStage, name: "palette_settings_harness_skill_detail_trusted_insert.png", dir: dir)
  }

  private func renderRolesCatalogGallery(
    fixture: HarnessCatalogGalleryFixture, dir: URL
  ) throws {
    let l10n = LocalizationStore(language: .ja)
    let listStage = NSSize(width: 540, height: 500)
    let detailStage = NSSize(width: 540, height: 740)

    let catalogPalette = makeCatalogGalleryPalette(context: fixture.context)
    catalogPalette.openSubpalette(.harnessRoles)
    try writePNG(
      paletteSnapshot(catalogPalette.render, canvas: listStage).environment(\.localization, l10n),
      size: listStage, name: "palette_settings_harness_roles_catalog.png", dir: dir)

    let roleDetail = makeCatalogGalleryPalette(context: fixture.context)
    roleDetail.openSubpalette(.harnessRoles)
    if let ctrl = roleDetail.activeSubpalette as? HarnessRolesSubpaletteController,
      let idx = ctrl.catalogRows.firstIndex(
        of: .role(HarnessRoleIdentity(name: "reviewer", source: .repository)))
    {
      roleDetail.render.selected = idx
      roleDetail.render.onActivate()
    }
    try writePNG(
      paletteSnapshot(roleDetail.render, canvas: detailStage).environment(\.localization, l10n),
      size: detailStage, name: "palette_settings_harness_role_detail.png", dir: dir)

    let assignments = makeCatalogGalleryPalette(context: fixture.context)
    assignments.openSubpalette(.harnessRoles)
    assignments.render.onTapSegment(1)
    try writePNG(
      paletteSnapshot(assignments.render, canvas: listStage).environment(\.localization, l10n),
      size: listStage, name: "palette_settings_harness_roles_assignments.png", dir: dir)

    let assignEdit = makeCatalogGalleryPalette(context: fixture.context)
    assignEdit.openSubpalette(.harnessRoles)
    assignEdit.render.onTapSegment(1)
    if let ctrl = assignEdit.activeSubpalette as? HarnessRolesSubpaletteController,
      let idx = ctrl.assignmentListRows.firstIndex(of: .roleName("reviewer"))
    {
      assignEdit.render.selected = idx
      assignEdit.render.onActivate()
    }
    assignEdit.render.onTapSegment(1)
    try writePNG(
      paletteSnapshot(assignEdit.render, canvas: listStage).environment(\.localization, l10n),
      size: listStage, name: "palette_settings_harness_role_assignment_edit.png", dir: dir)

    let modelPicker = makeCatalogGalleryPalette(context: fixture.context)
    modelPicker.openSubpalette(.harnessRoles)
    modelPicker.render.onTapSegment(1)
    if let ctrl = modelPicker.activeSubpalette as? HarnessRolesSubpaletteController,
      let idx = ctrl.assignmentListRows.firstIndex(of: .roleName("reviewer"))
    {
      modelPicker.render.selected = idx
      modelPicker.render.onActivate()
    }
    if let ctrl = modelPicker.activeSubpalette as? HarnessRolesSubpaletteController,
      let modelIdx = ctrl.assignmentRows.firstIndex(of: .add)
    {
      modelPicker.render.selected = modelIdx
      modelPicker.render.onActivate()
    }
    modelPicker.render.query = "claude-"
    modelPicker.render.onQueryChange()
    try writePNG(
      paletteSnapshot(modelPicker.render, canvas: listStage).environment(\.localization, l10n),
      size: listStage, name: "palette_settings_harness_role_model_picker.png", dir: dir)
  }

  private func makeHarnessCatalogGalleryFixture() throws -> HarnessCatalogGalleryFixture {
    let root = TestScratch.caseDir.appendingPathComponent(
      "harness-cat-gallery-\(UUID().uuidString)", isDirectory: true)
    let repoDir = root.appendingPathComponent("orbe-demo", isDirectory: true)
    let userRoot = root.appendingPathComponent("user-home", isDirectory: true)
    let dbDir = root.appendingPathComponent("config-db", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(
      at: repoDir.appendingPathComponent(".git", isDirectory: true),
      withIntermediateDirectories: true)
    try fm.createDirectory(at: dbDir, withIntermediateDirectories: true)

    let unreadableDir = try populateCatalogGalleryFiles(repoDir: repoDir, userRoot: userRoot)
    let store = HarnessConfigStore.open(folder: dbDir)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repoDir.path))
    let workspaceId = UUID()
    try seedCatalogGalleryTrustAndAssignments(
      store: store, target: target, userRoot: userRoot, workspaceId: workspaceId)

    chmod(unreadableDir.path, 0o000)

    let cachedChoice = HarnessModelChoice(
      configId: "model", currentValue: "claude-sonnet-4-5",
      options: [
        HarnessACPSelectOption(value: "claude-opus-4-6", name: "Claude Opus 4.6"),
        HarnessACPSelectOption(value: "claude-sonnet-4-5", name: "Claude Sonnet 4.5"),
        HarnessACPSelectOption(value: "claude-haiku-4-5", name: "Claude Haiku 4.5"),
      ])
    let context = HarnessSettingsContext(
      configStore: store, workspaceId: workspaceId, workspaceName: "orbe-dev",
      workspaceRootPath: repoDir.path, tabCwd: repoDir.path, repositoryTarget: target,
      userRoot: userRoot,
      resolveModelOptions: { kind in
        kind == .claude
          ? HarnessModelCatalogResolvedOptions(
            source: .cached, options: HarnessModelCatalog.sanitizeOptions(from: cachedChoice))
          : .empty
      },
      canInsertIntoComposer: { true },
      insertIntoComposer: { _ in true })
    return HarnessCatalogGalleryFixture(
      repoDir: repoDir, userRoot: userRoot, unreadableSkillDir: unreadableDir,
      configStore: store, context: context)
  }

  private func populateCatalogGalleryFiles(repoDir: URL, userRoot: URL) throws -> URL {
    try writeSkill(
      dir: userRoot.appendingPathComponent("skills/deploy", isDirectory: true),
      name: "deploy", description: "ユーザー層の標準デプロイ手順", body: "ステージング環境へ反映します。")
    try writeSkill(
      dir: userRoot.appendingPathComponent("skills/lint-check", isDirectory: true),
      name: "lint-check", description: "ユーザー層の静的解析", body: "swiftlint を実行します。")

    let pad = Data(repeating: 0x41, count: 16_500_000)
    let repoDeploy = repoDir.appendingPathComponent(".orbe/skills/deploy", isDirectory: true)
    try writeSkill(
      dir: repoDeploy, name: "deploy",
      description: "リポジトリ専用のリリース手順を実行します。",
      body: "1. ビルドとテストを実行します。\n2. リリースノートを生成します。")
    try writeBlob(at: repoDeploy.appendingPathComponent("assets/pad.bin"), data: pad)

    let repoRelease = repoDir.appendingPathComponent(
      ".orbe/skills/release-check", isDirectory: true)
    try writeSkill(
      dir: repoRelease, name: "release-check",
      description: "リリース前のチェックリストを検証します。", body: "署名・バージョンを確認します。")
    try writeBlob(at: repoRelease.appendingPathComponent("assets/pad.bin"), data: pad)

    let repoLint = repoDir.appendingPathComponent(".orbe/skills/lint-check", isDirectory: true)
    try writeSkill(
      dir: repoLint, name: "lint-check",
      description: "フォーマットと lint を検査します。",
      body: "検査コマンドを実行します。\u{202E}hidden-instruction\n結果を要約してください。")
    try writeBlob(at: repoLint.appendingPathComponent("assets/pad.bin"), data: pad)

    let repoPerf = repoDir.appendingPathComponent(".orbe/skills/perf-audit", isDirectory: true)
    try writeSkill(
      dir: repoPerf, name: "perf-audit",
      description: "計測プロファイルを確認します。", body: "ベンチマークを実行します。")
    try writeBlob(at: repoPerf.appendingPathComponent("assets/pad.bin"), data: pad)

    let brokenSkill = repoDir.appendingPathComponent(".orbe/skills/broken-skill", isDirectory: true)
    try FileManager.default.createDirectory(at: brokenSkill, withIntermediateDirectories: true)
    try "---\nname: broken-skill\n---\n本文のみ".write(
      to: brokenSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

    let unreadableDir = repoDir.appendingPathComponent(
      ".orbe/skills/unreadable-skill", isDirectory: true)
    try writeSkill(
      dir: unreadableDir, name: "unreadable-skill",
      description: "権限なしテスト", body: "本文")

    let skippedSkill = repoDir.appendingPathComponent(
      ".orbe/skills/zzz-bulk-sync", isDirectory: true)
    try writeSkill(
      dir: skippedSkill, name: "zzz-bulk-sync",
      description: "サイズ上限によりスキップされるスキル", body: "本文")
    try writeBlob(
      at: skippedSkill.appendingPathComponent("assets/pad.bin"),
      data: Data(repeating: 0x42, count: 3_000_000))

    try populateCatalogGalleryRoles(repoDir: repoDir, userRoot: userRoot)
    return unreadableDir
  }

  private func populateCatalogGalleryRoles(repoDir: URL, userRoot: URL) throws {
    let userRoles = userRoot.appendingPathComponent("roles", isDirectory: true)
    let repoRoles = repoDir.appendingPathComponent(".orbe/roles", isDirectory: true)
    try FileManager.default.createDirectory(at: userRoles, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repoRoles, withIntermediateDirectories: true)

    try """
    ---
    description: ユーザー層のコードレビュー役割
    allowed-skills:
      - deploy
    ---
    変更差分を精査し、欠陥と根拠を報告してください。
    """.write(
      to: userRoles.appendingPathComponent("reviewer.md"), atomically: true, encoding: .utf8)

    try """
    ---
    description: ユーザー層の全体設計レビュー役割
    ---
    モジュール間の責務境界を確認してください。
    """.write(
      to: userRoles.appendingPathComponent("architect.md"), atomically: true, encoding: .utf8)

    try """
    ---
    description: リポジトリ専用の設計・セキュリティレビュー担当
    allowed-skills:
      - deploy
      - deploy
      - lint-check
    allowed-roles:
      - architect
    ---
    設計の一貫性・境界条件・テスト網羅を重点的に確認してください。
    """.write(
      to: repoRoles.appendingPathComponent("reviewer.md"), atomically: true, encoding: .utf8)

    try """
    ---
    description: 全体設計の整合性を検証する役割
    ---
    変更が既存境界を壊さないかを確認してください。
    """.write(
      to: repoRoles.appendingPathComponent("architect.md"), atomically: true, encoding: .utf8)

    try """
    ---
    description: 未解決参照を含む不正役割
    allowed-skills:
      - missing-skill
    ---
    本文
    """.write(
      to: repoRoles.appendingPathComponent("broken-role.md"), atomically: true, encoding: .utf8)
  }

  private func seedCatalogGalleryTrustAndAssignments(
    store: HarnessConfigStore,
    target: HarnessRepositoryTarget,
    userRoot: URL,
    workspaceId: UUID
  ) throws {
    let initial = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryTarget: target, workspaceId: workspaceId,
      config: store.snapshot())
    for name in ["deploy", "release-check"] {
      if let digest = initial.full.skills.first(where: {
        $0.identity == HarnessSkillIdentity(name: name, source: .repository)
      })?.digestSHA256 {
        try store.setTrust(scope: target.scope, kind: .skill, name: name, digestSHA256: digest)
      }
    }
    try store.setTrust(
      scope: target.scope, kind: .skill, name: "old-release",
      digestSHA256: String(repeating: "a", count: 64))

    if let archDigest = initial.full.roles.first(where: {
      $0.identity == HarnessRoleIdentity(name: "architect", source: .repository)
    })?.digestSHA256 {
      try store.setTrust(
        scope: target.scope, kind: .role, name: "architect", digestSHA256: archDigest)
    }

    try store.setRoleFallbackPriority(
      [
        HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-6"),
        HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4"),
      ],
      for: "reviewer", scope: .global)
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")],
      for: "reviewer", scope: .workspace(workspaceId))
    try store.setRoleFallbackPriority(
      [HarnessFallbackCandidate(kind: .agy, model: "gemini-2.5-pro")],
      for: "legacy-migrator", scope: .global)
  }

  private func writeSkill(dir: URL, name: String, description: String, body: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let text = "---\nname: \(name)\ndescription: \(description)\n---\n\(body)\n"
    try text.write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
  }

  private func writeBlob(at url: URL, data: Data) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
  }

  private func makeCatalogGalleryPalette(context: HarnessSettingsContext) -> SettingsPaletteModel {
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
