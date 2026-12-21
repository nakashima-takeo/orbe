import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「合成プレビュー」サブパレットと `HarnessPromptComposer.previewRuntime(..., catalog:config:)` の
/// 純関数一致・スキル/役割件数正確性・入場時単一スナップショット保持と再入場での最新反映・
/// 32,768 スカラー表示上限と完全原文コピーを守る。
///
/// 壊れると何が起きるか: プレビュー結果が実行時の合成結果と食い違う、
/// 切替時に入場カタログと最新 DB 状態が 2 時点混在する、再入場しても最新変更が反映されない、
/// または 32,768 文字超のプロンプトでクリップボードコピーまで途中切断される。
@MainActor
final class HarnessPromptPreviewSettingsTests: OrbeTestCase {
  private struct Fixture {
    let base: URL
    let userRoot: URL
    let repo: URL
    let store: HarnessConfigStore
    let target: HarnessRepositoryTarget
    let workspaceId: UUID
  }

  func writeSkill(at dir: URL, name: String, desc: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: \(desc)\n---\nbody\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  func writeRole(at file: URL, yaml: String, body: String) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\n\(yaml)---\n\(body)".utf8).write(to: file)
  }

  private func makeFixture() throws -> Fixture {
    let base = TestScratch.caseDir.appendingPathComponent(
      "preview-fx-\(UUID().uuidString)", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)

    try writeSkill(at: userRoot.appendingPathComponent("skills/alpha"), name: "alpha", desc: "a")
    try writeSkill(at: userRoot.appendingPathComponent("skills/beta"), name: "beta", desc: "b")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/helper.md"), yaml: "description: h\n", body: "hb")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/worker.md"),
      yaml: "description: w\nallowed-skills: [alpha]\nallowed-roles: [helper]\n",
      body: "worker-body")
    try Data("claude-shared-body\n".utf8).write(to: repo.appendingPathComponent("CLAUDE.md"))

    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path))
    let commonDir = try XCTUnwrap(target.gitCommonDir)
    let wsId = UUID()
    let store = HarnessConfigStore.open()
    try store.setInstruction("global-inst", scope: .global)
    try store.setInstruction("repo-inst", scope: .repository(commonDir))
    try store.setInstruction("ws-inst", scope: .workspace(wsId))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    let shared = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: store.snapshot())
    let digest = try XCTUnwrap(shared.entries.first?.digestSHA256)
    try store.setTrust(
      scope: target.scope, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: digest)

    return Fixture(
      base: base, userRoot: userRoot, repo: repo, store: store, target: target, workspaceId: wsId)
  }

  /// `previewRuntime` が実行時 `composeForRuntime(preloaded:)` と親・有効役割で完全一致し、
  /// `skillCount`/`roleCount` が採用件数と一致すること、および `HarnessPromptPreviewModel` が
  /// 開封時解決済みの `context.repositoryTarget` を基準に固定することを検証する。
  func testPreloadedPreviewMatchesRuntimeComposeAndPinsContextRepositoryTarget() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }
    let config = fx.store.snapshot()
    let catalog = HarnessCatalogLoader.loadRuntime(
      userRoot: fx.userRoot, repositoryPath: fx.repo.path,
      workspaceId: fx.workspaceId, config: config)

    let rootPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: fx.workspaceId, catalog: catalog, config: config)
    let rootCompose = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .root, workspaceId: fx.workspaceId, preloaded: catalog, config: config
    )
    XCTAssertEqual(rootPreview, rootCompose, "親の previewRuntime と composeForRuntime が完全一致")
    XCTAssertEqual(rootPreview.skillCount, 2, "親は有効スキル 2 件を全て採用")
    XCTAssertEqual(rootPreview.roleCount, 2, "親は有効役割 2 件を全て採用")

    let workerDef = try XCTUnwrap(catalog.runtime.rolesByName["worker"]?.definition)
    let workerPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(workerDef.identity),
      workspaceId: fx.workspaceId, catalog: catalog, config: config)
    let workerCompose = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .roleChild(workerDef, canSpawnAgent: true),
      workspaceId: fx.workspaceId, preloaded: catalog, config: config)
    XCTAssertEqual(workerPreview, workerCompose, "有効役割で previewRuntime と composeForRuntime が一致")
    XCTAssertEqual(workerPreview.skillCount, 1, "worker は allowed-skills 絞り込み後の 1 件")
    XCTAssertEqual(workerPreview.roleCount, 1, "worker は allowed-roles 絞り込み後の 1 件")

    let missingPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(.init(name: "missing", source: .user)),
      workspaceId: fx.workspaceId, catalog: catalog, config: config)
    XCTAssertEqual(missingPreview.roleUnavailableReason, "ユーザー層の役割「missing」が見つかりません。")

    // #38: context.repositoryTarget が固定されていれば tabCwd が別パスでも再解決せず固定対象を使う。
    let otherDir = fx.base.appendingPathComponent("other-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let pinnedCtx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      workspaceRootPath: otherDir.path, tabCwd: otherDir.path, repositoryTarget: fx.target,
      userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    let pinnedModel = HarnessPromptPreviewModel(context: pinnedCtx, initialAgent: .claude)
    XCTAssertEqual(pinnedModel.preview.repositoryTarget, fx.target)
    XCTAssertTrue(pinnedModel.preview.text.contains("repo-inst"))
    XCTAssertTrue(pinnedModel.preview.text.contains("claude-shared-body"))
  }

  /// 入場後にディスク上のスキルや外部設定・信頼記録が変更されても、同一表示中の CLI 切替では
  /// 入場時の単一スナップショットとカタログを一貫保持し、再入場で最新の変更を反映する。
  func testPreviewKeepsSingleEntranceSnapshotAndReflectsUpdatesOnReentry() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }
    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      workspaceRootPath: fx.repo.path, tabCwd: fx.repo.path, repositoryTarget: fx.target,
      userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })

    let model = HarnessPromptPreviewModel(context: ctx)
    XCTAssertTrue(model.isConfigAvailable)
    XCTAssertEqual(model.preview.skillCount, 2)
    XCTAssertEqual(
      model.preview.sections.map(\.kind),
      [
        .baseTemplate, .globalInstruction, .sharedInstruction(.claudeMd),
        .repositoryInstruction, .workspaceInstruction, .skills, .roles,
      ], "追記順: グローバル → チーム共有補完 → リポジトリ共通 → workspace 固有")

    // 入場後にディスク上のスキル・ローカル指示・チーム共有方針・信頼記録を外部更新する。
    try writeSkill(at: fx.userRoot.appendingPathComponent("skills/gamma"), name: "gamma", desc: "g")
    try fx.store.setInstruction("global-updated", scope: .global)
    try fx.store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global)
    try fx.store.revokeTrust(scope: fx.target.scope, kind: .instructionFile, name: "CLAUDE.md")

    // 同一入場中の切替は、入場時の単一スナップショットとカタログを一貫保持する。
    model.selectAgent(.codex)
    XCTAssertEqual(model.preview.skillCount, 2, "入場時 1 回読込のカタログを保持しディスク再走査しない")
    XCTAssertTrue(model.preview.text.contains("global-inst"), "入場時スナップショットの指示を保持する")
    XCTAssertFalse(model.preview.text.contains("global-updated"))
    XCTAssertEqual(model.instructionCharCount(for: .globalInstruction), "global-inst".count)
    XCTAssertFalse(model.preview.text.contains("claude-shared-body"), "入場時は codex 既定 cli-native")

    model.selectAgent(.claude)
    XCTAssertTrue(
      model.preview.text.contains("claude-shared-body"), "入場時スナップショットの信頼記録を維持する")

    // 再入場すると、最新のカタログ・指示・チーム共有方針・信頼取消がすべて反映される。
    let reentered = HarnessPromptPreviewModel(context: ctx)
    XCTAssertEqual(reentered.preview.skillCount, 3, "再入場で新規スキルが反映される")
    XCTAssertTrue(reentered.preview.text.contains("global-updated"))
    XCTAssertEqual(reentered.instructionCharCount(for: .globalInstruction), "global-updated".count)
    XCTAssertFalse(reentered.preview.text.contains("claude-shared-body"), "再入場で信頼取消が反映される")

    reentered.selectAgent(.codex)
    let codexEntry = try XCTUnwrap(
      reentered.preview.sharedInstructions.entries.first { $0.file == .claudeMd })
    XCTAssertEqual(codexEntry.policy.mode, .orbeAppend, "再入場で codex 方針変更が反映される")
    XCTAssertNil(codexEntry.includedContent, "信頼取消済みのため補完されない")
  }

  /// 初期 CLI タブ・役割×CLI 切替・`customBodyFocusesCard`・32,768 スカラー表示上限と
  /// クリップボード全文コピー・`copiedFeedback` リセットを検証する。
  func testAgentRoleSwitchingDisplayTruncationAndFullTextClipboardCopy() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }
    let longInstruction = String(repeating: "あ", count: 35_000)
    try fx.store.setInstruction(longInstruction, scope: .global)

    var copiedTexts: [String] = []
    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      workspaceRootPath: fx.repo.path, tabCwd: fx.repo.path, repositoryTarget: fx.target,
      userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { copiedTexts.append($0) })

    try fx.store.recordManualSelection(kind: .agy, model: nil)
    try fx.store.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .codex, model: "gpt-5.4")], scope: .global)
    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)
    palette.openSubpalette(.harnessPromptPreview)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessPromptPreviewSubpaletteController)

    XCTAssertEqual(ctrl.previewModel.activeAgent, .codex, "初期 CLI は直近の手動選択より全体優先順の先頭を優先する")
    XCTAssertTrue(palette.render.customBodyFocusesCard)
    XCTAssertEqual(palette.render.segments.map(\.label), ["claude", "codex", "agy"])
    XCTAssertTrue(palette.render.segments[1].active)

    // 32,768 スカラー表示上限と完全原文コピーの一致。
    XCTAssertTrue(ctrl.previewModel.isDisplayTruncated)
    XCTAssertEqual(ctrl.previewModel.displayText.unicodeScalars.count, 32_768)
    XCTAssertGreaterThan(ctrl.previewModel.preview.text.unicodeScalars.count, 35_000)

    ctrl.previewModel.copyFullText()
    XCTAssertTrue(ctrl.previewModel.copiedFeedback)
    XCTAssertEqual(copiedTexts, [ctrl.previewModel.preview.text], "コピーは切り詰め前の完全原文")

    // Tab で CLI 切替すると copiedFeedback がリセットされセグメント同期する。
    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.previewModel.activeAgent, .agy)
    XCTAssertTrue(palette.render.segments[2].active)
    XCTAssertFalse(ctrl.previewModel.copiedFeedback)

    // 役割切替で役割本文適用状態と本文が切り替わる。
    let workerId = HarnessRoleIdentity(name: "worker", source: .user)
    ctrl.previewModel.selectTarget(.role(workerId))
    XCTAssertTrue(ctrl.previewModel.hasAppliedRoleBody)
    XCTAssertTrue(ctrl.previewModel.preview.text.contains("worker-body"))

    // ← で root へ戻り、合成プレビュー行に選択が復元される。
    palette.render.onLeft()
    XCTAssertNil(palette.activeSubpalette)
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .subpalette(.harnessPromptPreview)))
  }

  /// 未信頼リポジトリ資産（未信頼スキル・未信頼役割）があっても `HarnessPromptPreviewModel` は
  /// `loadRuntime` 経由で未信頼資産を合成・候補へ混ぜず、未信頼役割指定の `previewRuntime` も
  /// fail-closed で利用不可理由を返す。
  func testPreviewRuntimeExcludesUntrustedRepositoryAssetsAndFailsClosed() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }

    // 未信頼リポジトリ資産を配置する（未信頼スキル・未信頼役割）。
    try writeSkill(
      at: fx.repo.appendingPathComponent(".orbe/skills/evil-skill"),
      name: "evil-skill", desc: "UNTRUSTED_SKILL_SECRET")
    try writeRole(
      at: fx.repo.appendingPathComponent(".orbe/roles/evil-role.md"),
      yaml: "description: evil\n", body: "UNTRUSTED_ROLE_SECRET")

    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      workspaceRootPath: fx.repo.path, tabCwd: fx.repo.path, repositoryTarget: fx.target,
      userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })

    let model = HarnessPromptPreviewModel(context: ctx)
    XCTAssertFalse(
      model.availableRoles.contains { $0.identity.name == "evil-role" },
      "未信頼リポジトリ役割は役割ピッカー候補へ出さない")
    XCTAssertEqual(model.preview.skillCount, 2, "未信頼スキルは件数に含めない")
    XCTAssertEqual(model.preview.roleCount, 2, "未信頼役割は件数に含めない")
    XCTAssertFalse(model.preview.text.contains("UNTRUSTED_SKILL_SECRET"))
    XCTAssertFalse(model.preview.text.contains("UNTRUSTED_ROLE_SECRET"))

    let untrustedRole = HarnessRoleIdentity(name: "evil-role", source: .repository)
    let denied = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(untrustedRole), workspaceId: fx.workspaceId,
      catalog: model.catalog, config: fx.store.snapshot())
    XCTAssertNotNil(denied.roleUnavailableReason, "未信頼役割のプレビューは利用不可理由を返す")
    XCTAssertEqual(denied.skillCount, 0)
    XCTAssertEqual(denied.roleCount, 0)
    XCTAssertFalse(
      denied.sections.contains {
        if case .roleBody = $0.kind { return true }
        return $0.kind == .skills || $0.kind == .roles
      }, "利用不可役割では役割本文・ツール一覧を出さない")
    XCTAssertFalse(denied.text.contains("UNTRUSTED_ROLE_SECRET"))
  }

  /// `HarnessPromptSection.body` 基準の文字数算出（複数段落 `\n\n` 含む）、空本文役割での
  /// `hasAppliedRoleBody == false`、および不可視文字を含むプロンプトの可視エスケープと生原文コピーを検証する。
  func testSectionBodyCharCountEmptyRoleBodyAndHiddenCharacterPreview() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }

    // 本文が空白・改行のみの有効役割、U+200B のみの有効役割、および複数段落・1 文字の指示を設定する。
    try writeRole(
      at: fx.userRoot.appendingPathComponent("roles/empty-body.md"),
      yaml: "description: empty role\n", body: "  \r\n\t ")
    try writeRole(
      at: fx.userRoot.appendingPathComponent("roles/zwsp-body.md"),
      yaml: "description: zwsp role\n", body: "\u{200B}")
    try fx.store.setInstruction("  para1\r\n\r\npara2\u{202E}  ", scope: .global)
    try fx.store.setInstruction("X", scope: .workspace(fx.workspaceId))

    var copied: [String] = []
    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      workspaceRootPath: fx.repo.path, tabCwd: fx.repo.path, repositoryTarget: fx.target,
      userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { copied.append($0) })

    let model = HarnessPromptPreviewModel(context: ctx)
    let expectedGlobalBody = "para1\n\npara2\u{202E}"
    let globalSection = try XCTUnwrap(
      model.preview.sections.first { $0.kind == .globalInstruction })
    XCTAssertEqual(globalSection.body, expectedGlobalBody, "section.body は見出しを除いた正規化本文を持つ")
    XCTAssertEqual(
      model.instructionCharCount(for: .globalInstruction), expectedGlobalBody.count,
      "複数段落を含む指示も section.body.count で正確に数える")
    XCTAssertEqual(model.instructionCharCount(for: .workspaceInstruction), 1)
    XCTAssertFalse(model.hasAppliedRoleBody, ".root 選択時は hasAppliedRoleBody == false")

    // 不可視文字は表示プレビューで可視エスケープされる一方、全文コピーは生原本を保つ。
    XCTAssertTrue(model.containsHiddenCharacters)
    XCTAssertTrue(model.displayText.contains("\\u{202E}"))
    model.copyFullText()
    XCTAssertEqual(copied, [model.preview.text])
    XCTAssertTrue(copied[0].contains("\u{202E}"), "コピーはエスケープ前の生原本をそのまま渡す")

    // 空本文の有効役割を選択したとき、.roleBody セクションはあるが body 空のため hasAppliedRoleBody == false。
    let emptyRoleId = HarnessRoleIdentity(name: "empty-body", source: .user)
    model.selectTarget(.role(emptyRoleId))
    let roleSection = try XCTUnwrap(
      model.preview.sections.first { $0.kind == .roleBody(emptyRoleId) })
    XCTAssertEqual(roleSection.text, "# あなたの役割: empty-body")
    XCTAssertEqual(roleSection.body, "")
    XCTAssertFalse(model.hasAppliedRoleBody, "空本文の有効役割は役割本文なしと判定する")

    // U+200B のみの本文は正規化後も空にならず出力されるため hasAppliedRoleBody == true。
    let zwspRoleId = HarnessRoleIdentity(name: "zwsp-body", source: .user)
    model.selectTarget(.role(zwspRoleId))
    let zwspSection = try XCTUnwrap(
      model.preview.sections.first { $0.kind == .roleBody(zwspRoleId) })
    XCTAssertEqual(zwspSection.body, "\u{200B}")
    XCTAssertTrue(model.hasAppliedRoleBody, "U+200B のみの本文も出力されるため役割本文ありと判定する")
  }
}
