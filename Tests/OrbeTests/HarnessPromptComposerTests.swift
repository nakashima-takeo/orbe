import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessPromptComposerTests: OrbeTestCase {
  private static let wsId = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!

  func testRuntimeAndPreviewMatchOrderHeadingsAndOmitEmptyLayers() throws {
    prepareControlSocket()
    let fx = try makeFullFixture()
    defer { fx.store.close() }
    let snap = fx.store.snapshot()

    let loaded = loadRuntime(
      tabCwd: fx.repo.path, workspaceRootPath: fx.repo.path,
      workspaceId: Self.wsId, userRoot: fx.userRoot, config: snap)
    let rootRuntime = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .root(agent: nil), workspaceId: Self.wsId, preloaded: loaded,
      config: snap)
    let rootPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: Self.wsId, catalog: loaded, config: snap)
    XCTAssertEqual(rootRuntime, rootPreview, "親の実行時合成とプレビューが完全一致")
    XCTAssertTrue(
      rootRuntime.text.contains("`\(Self.wsId.uuidString)`"), "会話の workspace の ID を案内する")
    XCTAssertEqual(
      rootRuntime.sections.map(\.kind),
      [
        .baseTemplate, .globalInstruction, .sharedInstruction(.claudeMd),
        .sharedInstruction(.agentsMd), .repositoryInstruction, .workspaceInstruction,
        .skills, .agents, .modelPriorityNotes,
      ])
    XCTAssertTrue(rootRuntime.text.hasSuffix("\n"))
    XCTAssertEqual(fx.store.instruction(scope: .global), "  g1\r\ng2  ", "DB 原本は無改変")
    XCTAssertTrue(rootRuntime.text.contains("## グローバル指示\n\ng1\ng2"))
    XCTAssertEqual(rootRuntime.text.components(separatedBy: "# 指示\n\n").count - 1, 1)
    XCTAssertEqual(
      rootRuntime.text.components(separatedBy: "# 利用可能なスキルとエージェント\n\n").count - 1, 1)

    let childAgent = HarnessAgentDefinition(
      identity: .init(name: "worker", source: .user),
      instructions: "  r1\r\nr2  ")
    let childRuntime = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: childAgent, canSpawnAgent: true),
      workspaceId: Self.wsId, preloaded: loaded, config: snap)
    let childPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .agent(childAgent.identity), workspaceId: Self.wsId,
      catalog: loaded, config: snap)
    XCTAssertEqual(childRuntime, childPreview, "子の実行時合成とプレビューが完全一致")
    XCTAssertEqual(childRuntime.sections.last?.kind, .agentBody(childAgent.identity))
    XCTAssertEqual(childRuntime.sections.last?.text, "# エージェントの指示: worker\n\nr1\nr2")

    XCTAssertEqual(HarnessPromptComposer.assemble(sections: []), "")
    let plain = fx.base.appendingPathComponent("plain", isDirectory: true)
    try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
    let emptyLoaded = loadRuntime(
      tabCwd: plain.path, workspaceRootPath: plain.path, workspaceId: nil,
      userRoot: fx.base.appendingPathComponent("empty-home"), config: .emptyAvailable)
    let emptyPreview = HarnessPromptComposer.previewRuntime(
      kind: .codex, target: .root, workspaceId: nil, catalog: emptyLoaded, config: .emptyAvailable)
    XCTAssertEqual(emptyPreview.sections.map(\.kind), [.baseTemplate])
    XCTAssertFalse(emptyPreview.text.contains("# 指示"))
    XCTAssertFalse(emptyPreview.text.contains("# 利用可能なスキルとエージェント"))

    let unavailConfig = HarnessConfigSnapshot.unavailable(reason: "locked")
    let unavailLoaded = loadRuntime(
      tabCwd: fx.repo.path, workspaceRootPath: fx.repo.path, workspaceId: Self.wsId,
      userRoot: fx.base.appendingPathComponent("empty-home"), config: unavailConfig)
    let unavail = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: Self.wsId,
      catalog: unavailLoaded, config: unavailConfig)
    XCTAssertEqual(unavail.sections.map(\.kind), [.baseTemplate])
    XCTAssertFalse(unavail.sharedInstructions.isConfigAvailable)
  }

  func testRootWithAgentAppendsOnlyTheAgentInstructions() throws {
    let fx = try makeFullFixture()
    defer { fx.store.close() }
    let snap = fx.store.snapshot()
    let loaded = loadRuntime(
      tabCwd: fx.repo.path, workspaceRootPath: fx.repo.path,
      workspaceId: Self.wsId, userRoot: fx.userRoot, config: snap)
    func compose(agent: HarnessAgentDefinition?) -> HarnessSystemPromptPreview {
      HarnessPromptComposer.composeForRuntime(
        kind: .claude, session: .root(agent: agent), workspaceId: Self.wsId, preloaded: loaded,
        config: snap)
    }
    let agent = HarnessAgentDefinition(
      identity: .init(name: "worker", source: .user), instructions: "r1")

    let sections = compose(agent: agent).sections

    XCTAssertEqual(Array(sections.dropLast()), compose(agent: nil).sections)
    XCTAssertEqual(sections.last?.kind, .agentBody(agent.identity))
    XCTAssertEqual(sections.last?.body, "r1")
  }

  func testSymlinkedSharedFilesAreNotDeduplicatedAndRequireIndividualTrust() throws {
    let base = TestScratch.caseDir.appendingPathComponent("sym-dup", isDirectory: true)
    let dir = base.appendingPathComponent("dir", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("shared-body".utf8).write(to: dir.appendingPathComponent("AGENTS.md"))
    try FileManager.default.createSymbolicLink(
      atPath: dir.appendingPathComponent("CLAUDE.md").path, withDestinationPath: "AGENTS.md")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: dir.path))

    let store = HarnessConfigStore.open()
    defer { store.close() }
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .agentsMd, agent: .claude, scope: .global)
    let initial = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: store.snapshot())
    let digest = try XCTUnwrap(initial.entries[0].digestSHA256)
    try store.setSharedInstructionTrust(
      scope: target.scope, file: .claudeMd, digestSHA256: digest)

    let snap1 = store.snapshot()
    let cat1 = loadRuntime(
      tabCwd: dir.path, workspaceRootPath: dir.path, workspaceId: nil,
      userRoot: base.appendingPathComponent("no-home"), config: snap1)
    let onlyOne = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: nil, catalog: cat1, config: snap1)
    XCTAssertEqual(onlyOne.sections.map(\.kind), [.baseTemplate, .sharedInstruction(.claudeMd)])

    try store.setSharedInstructionTrust(
      scope: target.scope, file: .agentsMd, digestSHA256: digest)
    let snap2 = store.snapshot()
    let cat2 = loadRuntime(
      tabCwd: dir.path, workspaceRootPath: dir.path, workspaceId: nil,
      userRoot: base.appendingPathComponent("no-home"), config: snap2)
    let both = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: nil, catalog: cat2, config: snap2)
    XCTAssertEqual(
      both.sections.map(\.kind),
      [.baseTemplate, .sharedInstruction(.claudeMd), .sharedInstruction(.agentsMd)])
  }

  func testTemplateContractsAndAdoptedChildAgentAuthoritativeness() throws {
    let base = TestScratch.caseDir.appendingPathComponent("adopted-agent", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/s1"), name: "s1", desc: "user skill")
    try ExtensionCatalogFixture.agent(in: userRoot, "worker", description: "d", body: "disk-body")

    let rootText = HarnessPromptTemplate.render(
      mode: .root, hasAgentTool: false, hasControlServer: true, workspaceId: UUID())
    XCTAssertTrue(rootText.contains("`\(HarnessMCPServer.serverName)`"))
    XCTAssertTrue(rootText.contains("## Skill"))
    XCTAssertTrue(rootText.contains("## Agent"))
    XCTAssertTrue(rootText.contains("親セッションからは使用できません"))
    XCTAssertTrue(rootText.contains("<<<ORBE_DELIVERY"))
    XCTAssertTrue(rootText.contains("<<<END_ORBE_DELIVERY"))
    let allKinds: [HarnessDeliveryKind] = [
      .human, .skill, .fromParent, .childDone, .childFailed, .childQuestion, .userAnswer, .notice,
    ]
    for kind in allKinds {
      XCTAssertTrue(rootText.contains("`\(kind.rawValue)`"), "kind \(kind.rawValue) を記載")
    }

    let catalog = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil, userRoot: userRoot,
      config: .emptyAvailable)

    let blank = HarnessAgentDefinition(
      identity: .init(name: "worker", source: .user), instructions: "   ")
    let outBlank = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: blank, canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertTrue(outBlank.sections[0].text.contains("## Skill"), "エージェントありの子にも Skill を公開する")
    XCTAssertTrue(outBlank.sections[0].text.contains("## Agent"))
    XCTAssertFalse(outBlank.sections[0].text.contains("親セッションからは使用できません"))
    XCTAssertTrue(outBlank.sections.contains { $0.kind == .skills })
    XCTAssertTrue(outBlank.sections.contains { $0.kind == .agents })
    XCTAssertFalse(
      outBlank.sections.contains {
        if case .agentBody = $0.kind { return true }
        return false
      }, "空の指示はエージェントの節を出さない")
    XCTAssertFalse(outBlank.text.contains("disk-body"))

    let deepest = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: blank, canSpawnAgent: false), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertTrue(deepest.sections[0].text.contains("## Skill"))
    XCTAssertFalse(deepest.sections[0].text.contains("## Agent"))
    XCTAssertTrue(deepest.sections.contains { $0.kind == .skills })
    XCTAssertFalse(deepest.sections.contains { $0.kind == .agents })

    let staleRepoAgent = HarnessAgentDefinition(
      identity: .init(name: "worker", source: .repository), instructions: "pinned-repo")
    let outStale = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: staleRepoAgent, canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertTrue(outStale.sections[0].text.contains("## Skill"))
    XCTAssertTrue(outStale.sections[0].text.contains("## Agent"))
    XCTAssertEqual(outStale.sections.last?.text, "# エージェントの指示: worker\n\npinned-repo")
  }

  func testControlServerGuidanceAppearsOnlyWhenServerIsSent() {
    for isSent in [true, false] {
      let text = HarnessPromptTemplate.render(
        mode: .root, hasAgentTool: false, hasControlServer: isSent, workspaceId: Self.wsId)
      XCTAssertEqual(text.contains(HarnessControlMCPServer.serverName), isSent, "送る: \(isSent)")
      XCTAssertEqual(text.contains("ジョブ（定期実行や自動化）"), isSent, "送る: \(isSent)")
    }
  }

  func testListsExcludeUntrustedSanitizeDescriptionsAndRejectUnavailableOrBadTabCwd() throws {
    let base = TestScratch.caseDir.appendingPathComponent("lists-badcwd", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)
    let longDesc = "line1\n\tline2 " + String(repeating: "a", count: 600)
    try writeSkill(
      at: userRoot.appendingPathComponent("skills/ok-skill"), name: "ok-skill", desc: longDesc)
    try writeSkill(
      at: repo.appendingPathComponent(".orbe/skills/pending"), name: "pending", desc: "untrusted")
    try ExtensionCatalogFixture.agent(in: userRoot, "lead", description: "lead agent", body: "lead")
    try ExtensionCatalogFixture.agent(in: userRoot, "wait-only", description: "wait")
    try ExtensionCatalogFixture.agent(
      in: repo.appendingPathComponent(".orbe"), "lead", description: "repo lead", body: "repo")
    try Data("secret-claude".utf8).write(to: repo.appendingPathComponent("CLAUDE.md"))

    let store = HarnessConfigStore.open()
    defer { store.close() }
    let repoTarget = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path))
    let commonDir = try XCTUnwrap(repoTarget.gitCommonDir)
    try store.setInstruction("global-ok", scope: .global)
    try store.setInstruction("repo-secret", scope: .repository(commonDir))
    try store.setInstruction("ws-ok", scope: .workspace(Self.wsId))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)

    let snap = store.snapshot()
    let rootCat = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: Self.wsId,
      userRoot: userRoot, config: snap)
    let root = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: Self.wsId, catalog: rootCat, config: snap)
    let skillsText = try XCTUnwrap(root.sections.first { $0.kind == .skills }?.text)
    let okLine = try XCTUnwrap(
      skillsText.split(separator: "\n").first { $0.hasPrefix("- ok-skill: ") })
    let sanitized = String(okLine.dropFirst("- ok-skill: ".count))
    XCTAssertTrue(sanitized.hasPrefix("line1 line2 a"), "複数行・タブを単一行スペース化")
    XCTAssertEqual(sanitized.unicodeScalars.count, HarnessTextSanitizer.maxToolTitleLimit)
    XCTAssertFalse(skillsText.contains("pending"), "未信頼リポジトリのスキルは一覧に出さない")

    let agentsText = try XCTUnwrap(root.sections.first { $0.kind == .agents }?.text)
    XCTAssertTrue(agentsText.contains("- lead: lead agent"))
    XCTAssertTrue(agentsText.hasSuffix("- wait-only: wait"))
    XCTAssertFalse(agentsText.contains("repo lead"), "未信頼リポジトリのエージェントは一覧に出さない")

    assertUnavailableAgentAndBadTabCwd(repo: repo, userRoot: userRoot, store: store)
  }

  private func assertUnavailableAgentAndBadTabCwd(
    repo: URL, userRoot: URL, store: HarnessConfigStore
  ) {
    let snap = store.snapshot()
    let repoCat = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil,
      userRoot: userRoot, config: snap)
    let badAgent = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .agent(.init(name: "lead", source: .repository)),
      workspaceId: nil, catalog: repoCat, config: snap)
    XCTAssertEqual(
      badAgent.agentUnavailableReason, "リポジトリが信頼されていないため、リポジトリ層のエージェント「lead」は継続できません。")
    XCTAssertFalse(badAgent.sections[0].text.contains("## Skill"))
    XCTAssertFalse(badAgent.sections[0].text.contains("## Agent"))
    XCTAssertFalse(
      badAgent.sections.contains {
        if case .agentBody = $0.kind { return true }
        return $0.kind == .skills || $0.kind == .agents
      })

    for badCwd in ["relative/path", "/tmp/bad\0cwd"] {
      let badCat = loadRuntime(
        tabCwd: badCwd, workspaceRootPath: repo.path, workspaceId: Self.wsId,
        userRoot: userRoot, config: snap)
      let isolated = HarnessPromptComposer.previewRuntime(
        kind: .claude, target: .root, workspaceId: Self.wsId, catalog: badCat, config: snap)
      XCTAssertNil(isolated.repositoryTarget, "\(badCwd)")
      XCTAssertEqual(
        isolated.sharedInstructions.entries.map(\.status),
        [.repositoryUnresolved, .repositoryUnresolved])
      XCTAssertFalse(isolated.text.contains("repo-secret"))
      XCTAssertFalse(isolated.text.contains("secret-claude"))
      XCTAssertTrue(isolated.text.contains("global-ok"))
      XCTAssertTrue(isolated.text.contains("ws-ok"))
      XCTAssertTrue(isolated.text.contains("ok-skill"), "ユーザー層は維持")
    }
  }
}

extension HarnessPromptComposerTests {
  private struct FullFixture {
    let base: URL
    let userRoot: URL
    let repo: URL
    let store: HarnessConfigStore
  }

  private func makeFullFixture() throws -> FullFixture {
    let base = TestScratch.caseDir.appendingPathComponent("full-compose", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)
    try writeSkill(at: userRoot.appendingPathComponent("skills/alpha"), name: "alpha", desc: "a")
    try ExtensionCatalogFixture.agent(in: userRoot, "helper", description: "h", body: "hb")
    try ExtensionCatalogFixture.agent(
      in: userRoot, "worker", description: "w", body: "  r1\r\nr2  ")
    try Data("claude-doc\r\n".utf8).write(to: repo.appendingPathComponent("CLAUDE.md"))
    try Data("agents-doc".utf8).write(to: repo.appendingPathComponent("AGENTS.md"))

    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path))
    let commonDir = try XCTUnwrap(target.gitCommonDir)
    let store = HarnessConfigStore.open()
    try store.setInstruction("  g1\r\ng2  ", scope: .global)
    try store.setInstruction("repo-inst", scope: .repository(commonDir))
    try store.setInstruction("ws-inst", scope: .workspace(Self.wsId))
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .global)
    try store.setSharedInstructionPolicy(
      .orbeAppend, file: .agentsMd, agent: .claude, scope: .global)
    let shared = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: store.snapshot())
    for entry in shared.entries {
      try store.setSharedInstructionTrust(
        scope: target.scope, file: entry.file,
        digestSHA256: try XCTUnwrap(entry.digestSHA256))
    }
    try store.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "claude-opus-4-7", note: "設計・調査")])
    return FullFixture(base: base, userRoot: userRoot, repo: repo, store: store)
  }

  func writeSkill(at dir: URL, name: String, desc: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let yamlDesc =
      desc.hasPrefix("\"") ? desc : "|\n  " + desc.replacingLiteral("\n", with: "\n  ")
    try Data("---\nname: \(name)\ndescription: \(yamlDesc)\n---\nbody\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  func loadRuntime(
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID?,
    userRoot: URL,
    config: HarnessConfigSnapshot
  ) -> HarnessExtensionRuntimeLoadResult {
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: tabCwd, workspaceRootPath: workspaceRootPath)
    return HarnessExtensionCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: effectivePath,
      policyForTarget: { config.extensionCatalogPolicy(target: $0, workspaceId: workspaceId) })
  }
}

extension HarnessPromptComposerTests {
  func testParentPromptDescribesChildFailureWhenNoCandidateCanRecover() {
    let prompt = HarnessPromptTemplate.render(
      mode: .root, hasAgentTool: true, hasControlServer: true, workspaceId: UUID())
    let line =
      "- 優先順が設定されていれば、作業途中や続行時に利用枠が尽きた子セッションは、"
      + "`cli`・`model` の指定の有無によらず、別の候補へ自動で引き継ぐか、利用枠の回復を待って再開します。"
      + "切り替えられる候補も、利用枠の回復を待てる候補もない場合は、子セッションを停止して親に失敗を通知します。"
    XCTAssertTrue(prompt.components(separatedBy: "\n").contains(line))
  }
}
