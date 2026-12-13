import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 「合成プレビュー」サブパレットの単一入場スナップショット契約——入場後の外部 DB 破損に対し、
/// 同一入場中の切替では入場時スナップショットを一貫維持し、再入場で全信頼・指示層を一括 fail-closed する。
extension HarnessPromptPreviewSettingsTests {
  private struct CorruptiblePreviewFixture {
    let store: HarnessConfigStore
    let raw: SQLiteDatabase
    let dbFile: URL
    let context: HarnessSettingsContext
    let repoRoleId: HarnessRoleIdentity
  }

  private func makeCorruptibleTrustedFixture(subdir: String) throws -> CorruptiblePreviewFixture {
    let base = TestScratch.caseDir.appendingPathComponent(
      "\(subdir)-\(UUID().uuidString)", isDirectory: true)
    let folder = base.appendingPathComponent("config", isDirectory: true)
    let seed = HarnessConfigStore.open(folder: folder)
    seed.close()
    let dbFile = folder.appendingPathComponent("db.sqlite")
    let raw = try SQLiteDatabase(url: dbFile)
    try raw.exec("PRAGMA journal_mode = DELETE; PRAGMA cache_size = 0;")
    let loaded = try HarnessConfigDatabase.verifyAndLoadInitial(raw)
    let store = HarnessConfigStore(
      opening: .opened(.init(database: HarnessConfigDatabase(raw), initialState: loaded)))

    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)
    try writeSkill(
      at: userRoot.appendingPathComponent("skills/user-sk"), name: "user-sk", desc: "u")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/user-rl.md"), yaml: "description: ur\n", body: "ub"
    )
    try writeSkill(
      at: repo.appendingPathComponent(".orbe/skills/repo-sk"),
      name: "repo-sk", desc: "REPO_SKILL_DESC")
    try writeRole(
      at: repo.appendingPathComponent(".orbe/roles/repo-rl.md"),
      yaml: "description: REPO_ROLE_DESC\n", body: "REPO_ROLE_BODY")
    try Data("claude-shared-body\n".utf8).write(to: repo.appendingPathComponent("CLAUDE.md"))

    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path))
    let commonDir = try XCTUnwrap(target.gitCommonDir)
    let wsId = UUID()
    try store.setInstruction("global-inst", scope: .global)
    try store.setInstruction("repo-inst", scope: .repository(commonDir))
    try store.setInstruction("ws-inst", scope: .workspace(wsId))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)

    let shared = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: store.snapshot())
    let sharedDigest = try XCTUnwrap(shared.entries.first?.digestSHA256)
    try store.setTrust(
      scope: target.scope, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: sharedDigest)

    let fullCatalog = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repo.path, workspaceId: wsId, configStore: store
    ).full
    let skillDigest = try XCTUnwrap(
      fullCatalog.skills.first { $0.name == "repo-sk" && $0.source == .repository }?.digestSHA256)
    try store.setTrust(
      scope: target.scope, kind: .skill, name: "repo-sk", digestSHA256: skillDigest)
    let repoRoleId = HarnessRoleIdentity(name: "repo-rl", source: .repository)
    let roleDigest = try XCTUnwrap(
      fullCatalog.roles.first { $0.identity == repoRoleId }?.digestSHA256)
    try store.setTrust(scope: target.scope, kind: .role, name: "repo-rl", digestSHA256: roleDigest)

    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: wsId, workspaceName: "main",
      workspaceRootPath: repo.path, tabCwd: repo.path, repositoryTarget: target,
      effectiveHarnessDefaultAgent: .claude, userRoot: userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    return CorruptiblePreviewFixture(
      store: store, raw: raw, dbFile: dbFile, context: ctx, repoRoleId: repoRoleId)
  }

  private func corruptDatabaseExternally(_ fx: CorruptiblePreviewFixture) throws {
    let size =
      (try FileManager.default.attributesOfItem(atPath: fx.dbFile.path)[.size] as? Int) ?? 4096
    let handle = try FileHandle(forUpdating: fx.dbFile)
    try handle.seek(toOffset: 0)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: size))
    try handle.close()
    try fx.raw.exec("PRAGMA shrink_memory;")
    try? fx.store.setInstruction("external-trigger", scope: .global)
  }

  /// 入場後に外部 DB 破損（`store.isAvailable: true -> false`）が起きても、同一入場中の CLI・役割切替は
  /// `isConfigAvailable == true` と入場時スナップショットを一貫維持し、再入場で `isConfigAvailable == false`
  /// かつローカル指示・信頼済み共有補完・信頼済みリポジトリ資産を一括 fail-closed する。
  func testPreviewKeepsSingleSnapshotAcrossExternalDbCorruptionAndFailsClosedOnReentry() throws {
    let fx = try makeCorruptibleTrustedFixture(subdir: "preview-corrupt-ssot")
    defer { fx.store.close() }

    let model = HarnessPromptPreviewModel(context: fx.context)
    XCTAssertTrue(model.isConfigAvailable)
    XCTAssertTrue(model.availableRoles.contains { $0.identity == fx.repoRoleId })
    XCTAssertTrue(model.preview.text.contains("claude-shared-body"))
    XCTAssertTrue(model.preview.text.contains("REPO_SKILL_DESC"))

    try corruptDatabaseExternally(fx)
    XCTAssertFalse(fx.store.isAvailable, "前提: 外部 DB 破損で store が利用不可になった")

    // 同一入場中の CLI・役割切替は入場時の単一スナップショットを一貫維持する（2 時点混在しない）。
    model.selectAgent(.codex)
    model.selectTarget(.role(fx.repoRoleId))
    XCTAssertTrue(model.isConfigAvailable)
    XCTAssertTrue(model.preview.sharedInstructions.isConfigAvailable)
    XCTAssertEqual(model.instructionCharCount(for: .globalInstruction), "global-inst".count)
    XCTAssertEqual(model.instructionCharCount(for: .repositoryInstruction), "repo-inst".count)
    XCTAssertEqual(model.instructionCharCount(for: .workspaceInstruction), "ws-inst".count)
    XCTAssertTrue(model.preview.text.contains("REPO_ROLE_BODY"))

    model.selectAgent(.claude)
    XCTAssertTrue(model.preview.text.contains("claude-shared-body"), "信頼済み共有補完も維持する")
    XCTAssertTrue(model.preview.text.contains("REPO_ROLE_BODY"))

    // 再入場では DB 利用不可となり、ローカル指示・信頼済み共有補完・信頼済みリポジトリ資産を一括遮断する。
    let reentered = HarnessPromptPreviewModel(context: fx.context)
    XCTAssertFalse(reentered.isConfigAvailable)
    XCTAssertFalse(reentered.preview.sharedInstructions.isConfigAvailable)
    XCTAssertNil(reentered.instructionCharCount(for: .globalInstruction))
    XCTAssertNil(reentered.instructionCharCount(for: .repositoryInstruction))
    XCTAssertNil(reentered.instructionCharCount(for: .workspaceInstruction))
    XCTAssertFalse(reentered.preview.text.contains("claude-shared-body"), "共有補完を遮断する")
    XCTAssertFalse(reentered.availableRoles.contains { $0.identity == fx.repoRoleId })
    XCTAssertFalse(reentered.preview.text.contains("REPO_SKILL_DESC"), "リポジトリスキルを遮断する")
    XCTAssertFalse(reentered.preview.text.contains("REPO_ROLE_DESC"), "リポジトリ役割を遮断する")
    XCTAssertEqual(reentered.preview.skillCount, 1, "ユーザー層スキルのみ残る")
    XCTAssertEqual(reentered.preview.roleCount, 1, "ユーザー層役割のみ残る")
  }
}
