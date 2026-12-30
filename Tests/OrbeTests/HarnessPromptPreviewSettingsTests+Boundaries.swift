import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPromptPreviewSettingsTests {
  private struct CorruptiblePreviewFixture {
    let store: HarnessConfigStore
    let raw: SQLiteDatabase
    let dbFile: URL
    let context: HarnessSettingsContext
    let repoAgentId: HarnessAgentIdentity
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
    try ExtensionCatalogFixture.agent(in: userRoot, "user-rl", description: "ur", body: "ub")
    try writeSkill(
      at: repo.appendingPathComponent(".orbe/skills/repo-sk"),
      name: "repo-sk", desc: "REPO_SKILL_DESC")
    try ExtensionCatalogFixture.agent(
      in: repo.appendingPathComponent(".orbe"), "repo-rl", description: "REPO_AGENT_DESC",
      body: "REPO_AGENT_BODY")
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
    try store.setSharedInstructionTrust(
      scope: target.scope, file: .claudeMd, digestSHA256: sharedDigest)

    try store.setRepositoryTrust(scope: target.scope)
    let repoAgentId = HarnessAgentIdentity(name: "repo-rl", source: .repository)

    let ctx = HarnessSettingsContext(
      configStore: store, workspaceId: wsId, workspaceName: "main",
      repositoryTarget: target,
      userRoot: userRoot,
      scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    return CorruptiblePreviewFixture(
      store: store, raw: raw, dbFile: dbFile, context: ctx, repoAgentId: repoAgentId)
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

  func testPreviewKeepsSingleSnapshotAcrossExternalDbCorruptionAndFailsClosedOnReentry() throws {
    let fx = try makeCorruptibleTrustedFixture(subdir: "preview-corrupt-ssot")
    defer { fx.store.close() }

    let model = HarnessPromptPreviewModel(context: fx.context)
    XCTAssertTrue(model.isConfigAvailable)
    guard case .trusted = model.repositoryExtensionsState else {
      return XCTFail("信頼済みの .orbe/ を反映する")
    }
    XCTAssertTrue(model.availableAgents.contains { $0.identity == fx.repoAgentId })
    XCTAssertTrue(model.preview.text.contains("claude-shared-body"))
    XCTAssertTrue(model.preview.text.contains("REPO_SKILL_DESC"))

    try corruptDatabaseExternally(fx)
    XCTAssertFalse(fx.store.isAvailable, "前提: 外部 DB 破損で store が利用不可になった")

    model.selectCLI(.codex)
    model.selectTarget(.agent(fx.repoAgentId))
    XCTAssertTrue(model.isConfigAvailable)
    XCTAssertTrue(model.preview.sharedInstructions.isConfigAvailable)
    XCTAssertEqual(model.instructionCharCount(for: .globalInstruction), "global-inst".count)
    XCTAssertEqual(model.instructionCharCount(for: .repositoryInstruction), "repo-inst".count)
    XCTAssertEqual(model.instructionCharCount(for: .workspaceInstruction), "ws-inst".count)
    XCTAssertTrue(model.preview.text.contains("REPO_AGENT_BODY"))

    model.selectCLI(.claude)
    XCTAssertTrue(model.preview.text.contains("claude-shared-body"), "信頼済み共有補完も維持する")
    XCTAssertTrue(model.preview.text.contains("REPO_AGENT_BODY"))

    let reentered = HarnessPromptPreviewModel(context: fx.context)
    XCTAssertFalse(reentered.isConfigAvailable)
    XCTAssertEqual(reentered.repositoryExtensionsState, .databaseUnavailable)
    XCTAssertFalse(reentered.preview.sharedInstructions.isConfigAvailable)
    XCTAssertNil(reentered.instructionCharCount(for: .globalInstruction))
    XCTAssertNil(reentered.instructionCharCount(for: .repositoryInstruction))
    XCTAssertNil(reentered.instructionCharCount(for: .workspaceInstruction))
    XCTAssertFalse(reentered.preview.text.contains("claude-shared-body"), "共有補完を遮断する")
    XCTAssertFalse(reentered.availableAgents.contains { $0.identity == fx.repoAgentId })
    XCTAssertFalse(reentered.preview.text.contains("REPO_SKILL_DESC"), "リポジトリスキルを遮断する")
    XCTAssertFalse(reentered.preview.text.contains("REPO_AGENT_DESC"), "リポジトリエージェントを遮断する")
    XCTAssertEqual(reentered.preview.skillCount, 1, "ユーザー層スキルのみ残る")
    XCTAssertEqual(reentered.preview.agentCount, 1, "ユーザー層エージェントのみ残る")
  }

  func testUntrustedAndUnresolvedRepositoryLoadOnlyUserLayer() throws {
    let base = TestScratch.caseDir.appendingPathComponent(
      "preview-orbe-\(UUID().uuidString)", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)
    try ExtensionCatalogFixture.agent(in: userRoot, "user-rl", description: "ur")
    try ExtensionCatalogFixture.agent(
      in: repo.appendingPathComponent(".orbe"), "repo-rl", description: "rr")
    let store = HarnessConfigStore.open()
    defer { store.close() }
    func context(target: HarnessRepositoryTarget?) -> HarnessSettingsContext {
      HarnessSettingsContext(
        configStore: store, workspaceId: UUID(), workspaceName: "main", repositoryTarget: target,
        userRoot: userRoot, scheduleDebounce: { _, _ in {} }, copyToClipboard: { _ in })
    }

    let untrusted = HarnessPromptPreviewModel(
      context: context(target: try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path))))
    XCTAssertEqual(untrusted.repositoryExtensionsState, .untrusted)
    XCTAssertEqual(untrusted.availableAgents.map(\.identity.name), ["user-rl"])

    let unresolved = HarnessPromptPreviewModel(context: context(target: nil))
    XCTAssertEqual(unresolved.repositoryExtensionsState, .unresolved)
    XCTAssertNil(unresolved.catalog.repositoryTarget)
    XCTAssertEqual(unresolved.availableAgents.map(\.identity.name), ["user-rl"])
    XCTAssertFalse(unresolved.hasIncompleteCatalog)
  }
}
