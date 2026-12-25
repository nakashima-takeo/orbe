import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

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

  func writeRoles(in packageRoot: URL, _ json: String) throws {
    try FileManager.default.createDirectory(at: packageRoot, withIntermediateDirectories: true)
    try Data(json.utf8).write(to: packageRoot.appendingPathComponent("roles.json"))
  }

  static let fixtureRolesJSON = #"""
    "helper": {"description": "h", "instructions": "hb"},
    "worker": {"description": "w", "instructions": "worker-body"}
    """#

  private func makeFixture() throws -> Fixture {
    let base = TestScratch.caseDir.appendingPathComponent(
      "preview-fx-\(UUID().uuidString)", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)

    try writeSkill(at: userRoot.appendingPathComponent("skills/alpha"), name: "alpha", desc: "a")
    try writeSkill(at: userRoot.appendingPathComponent("skills/beta"), name: "beta", desc: "b")
    try writeRoles(in: userRoot, "{\(Self.fixtureRolesJSON)}")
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
    try store.setSharedInstructionTrust(
      scope: target.scope, file: .claudeMd, digestSHA256: digest)

    return Fixture(
      base: base, userRoot: userRoot, repo: repo, store: store, target: target, workspaceId: wsId)
  }

  func testPreviewKeepsSingleEntranceSnapshotAndReflectsUpdatesOnReentry() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }
    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      repositoryTarget: fx.target,
      userRoot: fx.userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })

    let model = HarnessPromptPreviewModel(context: ctx)
    XCTAssertTrue(model.isConfigAvailable)
    XCTAssertEqual(model.preview.skillCount, 2)
    XCTAssertEqual(model.preview.repositoryTarget, fx.target)
    XCTAssertEqual(
      model.preview.sections.map(\.kind),
      [
        .baseTemplate, .globalInstruction, .sharedInstruction(.claudeMd),
        .repositoryInstruction, .workspaceInstruction, .skills, .roles,
      ], "追記順: グローバル → チーム共有補完 → リポジトリ共通 → workspace 固有")

    try writeSkill(at: fx.userRoot.appendingPathComponent("skills/gamma"), name: "gamma", desc: "g")
    try fx.store.setInstruction("global-updated", scope: .global)
    try fx.store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .codex, scope: .global)
    try fx.store.revokeSharedInstructionTrust(scope: fx.target.scope, file: .claudeMd)

    model.selectAgent(.codex)
    XCTAssertEqual(model.preview.skillCount, 2, "入場時 1 回読込のカタログを保持しディスク再走査しない")
    XCTAssertTrue(model.preview.text.contains("global-inst"), "入場時スナップショットの指示を保持する")
    XCTAssertFalse(model.preview.text.contains("global-updated"))
    XCTAssertEqual(model.instructionCharCount(for: .globalInstruction), "global-inst".count)
    XCTAssertFalse(model.preview.text.contains("claude-shared-body"), "入場時は codex 既定 cli-native")

    model.selectAgent(.claude)
    XCTAssertTrue(
      model.preview.text.contains("claude-shared-body"), "入場時スナップショットの信頼記録を維持する")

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

  func testAgentRoleSwitchingDisplayTruncationAndFullTextClipboardCopy() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }
    let longInstruction = String(repeating: "あ", count: 35_000)
    try fx.store.setInstruction(longInstruction, scope: .global)

    var copiedTexts: [String] = []
    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      repositoryTarget: fx.target,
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

    XCTAssertTrue(ctrl.previewModel.isDisplayTruncated)
    XCTAssertEqual(ctrl.previewModel.displayText.unicodeScalars.count, 32_768)
    XCTAssertGreaterThan(ctrl.previewModel.preview.text.unicodeScalars.count, 35_000)

    ctrl.previewModel.copyFullText()
    XCTAssertTrue(ctrl.previewModel.copiedFeedback)
    XCTAssertEqual(copiedTexts, [ctrl.previewModel.preview.text], "コピーは切り詰め前の完全原文")

    XCTAssertTrue(palette.render.onTab())
    XCTAssertEqual(ctrl.previewModel.activeAgent, .agy)
    XCTAssertTrue(palette.render.segments[2].active)
    XCTAssertFalse(ctrl.previewModel.copiedFeedback)

    let workerId = HarnessRoleIdentity(name: "worker", source: .user)
    ctrl.previewModel.selectTarget(.role(workerId))
    XCTAssertTrue(ctrl.previewModel.hasAppliedRoleBody)
    XCTAssertTrue(ctrl.previewModel.preview.text.contains("worker-body"))

    palette.render.onLeft()
    XCTAssertNil(palette.activeSubpalette)
    XCTAssertEqual(
      palette.render.selected, palette.rootRowIndex(for: .subpalette(.harnessPromptPreview)))
  }

  func testPreviewRuntimeExcludesUntrustedRepositoryAssetsAndFailsClosed() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }

    try writeSkill(
      at: fx.repo.appendingPathComponent(".orbe/skills/evil-skill"),
      name: "evil-skill", desc: "UNTRUSTED_SKILL_SECRET")
    try writeRoles(
      in: fx.repo.appendingPathComponent(".orbe"),
      #"{"evil-role": {"description": "evil", "instructions": "UNTRUSTED_ROLE_SECRET"}}"#)

    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      repositoryTarget: fx.target,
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

  func testSectionBodyCharCountEmptyRoleBodyAndHiddenCharacterPreview() throws {
    let fx = try makeFixture()
    defer { fx.store.close() }

    try writeRoles(
      in: fx.userRoot,
      "{\(Self.fixtureRolesJSON), "
        + #""empty-body": {"description": "empty role", "instructions": "  \r\n\t "}, "#
        + #""zwsp-body": {"description": "zwsp role", "instructions": "\u200b"}}"#)
    try fx.store.setInstruction("  para1\r\n\r\npara2\u{202E}  ", scope: .global)
    try fx.store.setInstruction("X", scope: .workspace(fx.workspaceId))

    var copied: [String] = []
    let ctx = HarnessSettingsContext(
      configStore: fx.store, workspaceId: fx.workspaceId, workspaceName: "main",
      repositoryTarget: fx.target,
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

    XCTAssertTrue(model.containsHiddenCharacters)
    XCTAssertTrue(model.displayText.contains("\\u{202E}"))
    model.copyFullText()
    XCTAssertEqual(copied, [model.preview.text])
    XCTAssertTrue(copied[0].contains("\u{202E}"), "コピーはエスケープ前の生原本をそのまま渡す")

    let emptyRoleId = HarnessRoleIdentity(name: "empty-body", source: .user)
    model.selectTarget(.role(emptyRoleId))
    XCTAssertNil(model.preview.roleUnavailableReason, "前提: 有効役割として解決される")
    XCTAssertFalse(model.preview.sections.contains { $0.kind == .roleBody(emptyRoleId) })
    XCTAssertFalse(model.hasAppliedRoleBody, "指示が空の有効役割は役割の指示なしと判定する")

    let zwspRoleId = HarnessRoleIdentity(name: "zwsp-body", source: .user)
    model.selectTarget(.role(zwspRoleId))
    let zwspSection = try XCTUnwrap(
      model.preview.sections.first { $0.kind == .roleBody(zwspRoleId) })
    XCTAssertEqual(zwspSection.body, "\u{200B}")
    XCTAssertTrue(model.hasAppliedRoleBody, "U+200B のみの指示も出力されるため役割の指示ありと判定する")
  }
}
