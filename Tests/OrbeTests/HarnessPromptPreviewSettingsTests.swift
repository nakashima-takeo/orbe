import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「合成プレビュー」サブパレットと `HarnessPromptComposer.previewRuntime(..., catalog:config:)` の
/// 純関数一致・スキル/役割件数正確性・入場時 1 回カタログ保持・指示/共有変更の即時反映・
/// 32,768 スカラー表示上限と完全原文コピーを守る。
///
/// 壊れると何が起きるか: プレビュー結果が実行時・既存 `preview(tabCwd:)` と食い違う、
/// CLI・役割切替のたびにディスク全走査が走る、ローカル指示やチーム共有の編集がプレビューへ反映されない、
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

  private func writeSkill(at dir: URL, name: String, desc: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("---\nname: \(name)\ndescription: \(desc)\n---\nbody\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  private func writeRole(at file: URL, yaml: String, body: String) throws {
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

  /// 事前読込 `RuntimeLoadResult` オーバーロードが既存 `preview(tabCwd:)` と親・有効役割・未登録役割の
  /// 全ケースで完全一致し、`skillCount`/`roleCount` が採用件数と一致することを検証する。
  func testPreloadedPreviewMatchesDiskPreviewAndReportsAccurateCounts() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }
    let config = fx.store.snapshot()
    let catalog = HarnessCatalogLoader.loadRuntime(
      userRoot: fx.userRoot, repositoryPath: fx.repo.path,
      workspaceId: fx.workspaceId, config: config)

    let targets: [HarnessPromptPreviewTarget] = [
      .root,
      .role(.init(name: "worker", source: .user)),
      .role(.init(name: "missing", source: .user)),
    ]
    for target in targets {
      let disk = HarnessPromptComposer.preview(
        kind: .claude, target: target, tabCwd: fx.repo.path, workspaceRootPath: fx.repo.path,
        workspaceId: fx.workspaceId, userRoot: fx.userRoot, config: config)
      let preloaded = HarnessPromptComposer.previewRuntime(
        kind: .claude, target: target, workspaceId: fx.workspaceId,
        catalog: catalog, config: config)
      XCTAssertEqual(preloaded, disk, "target=\(target) で既存 preview と完全一致")
    }

    let rootPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: fx.workspaceId, catalog: catalog, config: config)
    XCTAssertEqual(rootPreview.skillCount, 2, "親は有効スキル 2 件を全て採用")
    XCTAssertEqual(rootPreview.roleCount, 2, "親は有効役割 2 件を全て採用")

    let workerPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(.init(name: "worker", source: .user)),
      workspaceId: fx.workspaceId, catalog: catalog, config: config)
    XCTAssertEqual(workerPreview.skillCount, 1, "worker は allowed-skills 絞り込み後の 1 件")
    XCTAssertEqual(workerPreview.roleCount, 1, "worker は allowed-roles 絞り込み後の 1 件")
  }

  /// 入場後にディスク上のスキルを増やしても再走査せず初期カタログを保持する一方、
  /// 指示 3 層・チーム共有方針/信頼の変更は切替再合成へ即反映され追記順を保つ。
  func testPreviewKeepsPreloadedCatalogWhileReflectingInstructionAndSharedRuleUpdates() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }
    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      workspaceRootPath: fx.repo.path, tabCwd: fx.repo.path, repositoryTarget: fx.target,
      effectiveHarnessDefaultAgent: .claude, userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })

    let model = HarnessPromptPreviewModel(context: ctx)
    XCTAssertEqual(model.preview.skillCount, 2)
    XCTAssertEqual(
      model.preview.sections.map(\.kind),
      [
        .baseTemplate, .globalInstruction, .sharedInstruction(.claudeMd),
        .repositoryInstruction, .workspaceInstruction, .skills, .roles,
      ], "追記順: グローバル → チーム共有補完 → リポジトリ共通 → workspace 固有")

    // 入場後にディスクへ新規スキルを追加しても、切替時に再走査しない。
    try writeSkill(at: fx.userRoot.appendingPathComponent("skills/gamma"), name: "gamma", desc: "g")
    // ローカル指示と codex のチーム共有方針を更新して codex へ切り替えると即座に反映される。
    try fx.store.setInstruction("global-updated", scope: .global)
    try fx.store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global)

    model.selectAgent(.codex)
    XCTAssertEqual(model.preview.skillCount, 2, "入場時 1 回読込のカタログを保持しディスク再走査しない")
    XCTAssertTrue(model.preview.text.contains("global-updated"))
    XCTAssertTrue(model.preview.text.contains("claude-shared-body"))
    XCTAssertEqual(model.instructionCharCount(for: .globalInstruction), "global-updated".count)

    // 信頼を取り消して再切替するとチーム共有補完が即座に外れる。
    try fx.store.revokeTrust(scope: fx.target.scope, kind: .instructionFile, name: "CLAUDE.md")
    model.selectAgent(.claude)
    XCTAssertFalse(model.preview.text.contains("claude-shared-body"), "信頼取消が即反映される")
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
      effectiveHarnessDefaultAgent: .codex, userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} },
      copyToClipboard: { copiedTexts.append($0) })

    let palette = SettingsPaletteModel(
      values: ScopedSettingsValues(scope: .global, global: SettingsLayer()),
      fontNames: ["Menlo"], agents: ["claude", "codex", "agy"],
      localization: LocalizationStore(language: .ja), harnessContext: ctx)
    palette.openSubpalette(.harnessPromptPreview)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessPromptPreviewSubpaletteController)

    XCTAssertEqual(ctrl.previewModel.activeAgent, .codex, "初期 CLI は effectiveHarnessDefaultAgent")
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
}
