import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessPromptComposer` と `HarnessPromptTemplate` の合成順・実行時/プレビュー一致・
/// 空見出し省略・ツール節と接続採用済み役割の整合・保留除外一覧・`description` 無害化・
/// 利用不可役割プレビュー・不正 `tabCwd` の fail-closed を守る。
///
/// 壊れると何が起きるか: プレビューと実送信プロンプトが食い違う、指示の追記順が崩れる、
/// 未信頼・保留中のスキルや共有ファイルがプロンプトへ漏れる、または子のツール説明と
/// MCP 登録境界が不一致になりエージェントが未公開ツールを呼び続ける。
@MainActor
final class HarnessPromptComposerTests: OrbeTestCase {
  private static let wsId = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!

  /// 実行時合成とプレビューの完全一致、固定追記順、改行正規化/トリム、
  /// および空層・非 git・`workspaceId == nil`・DB 利用不可時の省略を守る。
  func testRuntimeAndPreviewMatchOrderHeadingsAndOmitEmptyLayers() throws {
    let fx = try makeFullFixture()
    defer { fx.store.close() }
    let snap = fx.store.snapshot()

    let loaded = loadRuntime(
      tabCwd: fx.repo.path, workspaceRootPath: fx.repo.path,
      workspaceId: Self.wsId, userRoot: fx.userRoot, config: snap)
    let rootRuntime = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .root, workspaceId: Self.wsId, preloaded: loaded, config: snap)
    let rootPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: Self.wsId, catalog: loaded, config: snap)
    XCTAssertEqual(rootRuntime, rootPreview, "親の実行時合成とプレビューが完全一致")
    XCTAssertEqual(
      rootRuntime.sections.map(\.kind),
      [
        .baseTemplate, .globalInstruction, .sharedInstruction(.claudeMd),
        .sharedInstruction(.agentsMd), .repositoryInstruction, .workspaceInstruction,
        .skills, .roles,
      ])
    XCTAssertTrue(rootRuntime.text.hasSuffix("\n"))
    XCTAssertEqual(fx.store.instruction(scope: .global), "  g1\r\ng2  ", "DB 原本は無改変")
    XCTAssertTrue(rootRuntime.text.contains("## グローバル指示\n\ng1\ng2"))
    XCTAssertEqual(rootRuntime.text.components(separatedBy: "# 指示\n\n").count - 1, 1)
    XCTAssertEqual(
      rootRuntime.text.components(separatedBy: "# 利用可能なスキルと役割\n\n").count - 1, 1)

    let childRole = HarnessRoleDefinition(
      identity: .init(name: "worker", source: .user),
      prompt: "  r1\r\nr2  ", allowedSkills: ["alpha"], allowedRoles: ["helper"])
    let childRuntime = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .roleChild(childRole, canSpawnAgent: true), workspaceId: Self.wsId,
      preloaded: loaded, config: snap)
    let childPreview = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(childRole.identity), workspaceId: Self.wsId,
      catalog: loaded, config: snap)
    XCTAssertEqual(childRuntime, childPreview, "子の実行時合成とプレビューが完全一致")
    XCTAssertEqual(childRuntime.sections.last?.kind, .roleBody(childRole.identity))
    XCTAssertEqual(childRuntime.sections.last?.text, "# あなたの役割: worker\n\nr1\nr2")

    // 空・非 git・workspaceId nil・DB 利用不可時は該当見出しごと省略する。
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
    XCTAssertFalse(emptyPreview.text.contains("# 利用可能なスキルと役割"))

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

  /// `CLAUDE.md -> AGENTS.md` の両方信頼時は重複排除せず両見出しを出力し、片方信頼なら信頼側のみ出力する。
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
    try store.setTrust(
      scope: target.scope, kind: .instructionFile, name: "CLAUDE.md", digestSHA256: digest)

    let snap1 = store.snapshot()
    let cat1 = loadRuntime(
      tabCwd: dir.path, workspaceRootPath: dir.path, workspaceId: nil,
      userRoot: base.appendingPathComponent("no-home"), config: snap1)
    let onlyOne = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: nil, catalog: cat1, config: snap1)
    XCTAssertEqual(onlyOne.sections.map(\.kind), [.baseTemplate, .sharedInstruction(.claudeMd)])

    try store.setTrust(
      scope: target.scope, kind: .instructionFile, name: "AGENTS.md", digestSHA256: digest)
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

  /// ベーステンプレートの結合契約（`orbeharness`・`HarnessDeliveryKind` 8 種・境界タグ・親の `AskParent` 不可）と、
  /// 子実行時合成が接続採用済み `role` を正本としてツール節・一覧・本文を保つことを守る。
  func testTemplateContractsAndAdoptedChildRoleAuthoritativeness() throws {
    let base = TestScratch.caseDir.appendingPathComponent("adopted-role", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/s1"), name: "s1", desc: "user skill")
    try writeSkill(
      at: repo.appendingPathComponent(".orbe/skills/held-skill"), name: "held-skill",
      desc: "untrusted")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/worker.md"),
      yaml: "description: d\nallowed-skills: [s1]\n", body: "disk-body")

    let rootText = HarnessPromptTemplate.render(
      mode: .root, hasSkillTool: false, hasAgentTool: false)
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

    // 1. 採用済み role が allowedSkills: [] なら、ディスクで増えていても Skill 節・一覧を省略し採用本文を使う。
    let lockedEmpty = HarnessRoleDefinition(
      identity: .init(name: "worker", source: .user),
      prompt: "   ", allowedSkills: [], allowedRoles: [])
    let emptyCat = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil, userRoot: userRoot,
      config: .emptyAvailable)
    let outEmpty = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .roleChild(lockedEmpty, canSpawnAgent: true), workspaceId: nil,
      preloaded: emptyCat,
      config: .emptyAvailable)
    XCTAssertFalse(outEmpty.sections[0].text.contains("## Skill"))
    XCTAssertFalse(outEmpty.sections[0].text.contains("## Agent"))
    XCTAssertFalse(outEmpty.sections[0].text.contains("親セッションからは使用できません"))
    XCTAssertFalse(outEmpty.sections.contains { $0.kind == .skills })
    XCTAssertEqual(outEmpty.sections.last?.text, "# あなたの役割: worker", "空本文は余計な空行なし")

    try assertHeldAndStaleChildRoleCompose(repo: repo, userRoot: userRoot)
  }

  private func assertHeldAndStaleChildRoleCompose(repo: URL, userRoot: URL) throws {
    // 2. 採用済み role の allowedSkills が保留のみでも Skill ツール節は出力し、一覧は省略。
    let heldOnly = HarnessRoleDefinition(
      identity: .init(name: "held-worker", source: .user),
      prompt: "adopted", allowedSkills: ["held-skill"], allowedRoles: [])
    try writeRole(
      at: userRoot.appendingPathComponent("roles/held-worker.md"),
      yaml: "description: d\nallowed-skills: [held-skill]\n", body: "disk")
    let heldCat = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil, userRoot: userRoot,
      config: .emptyAvailable)
    let outHeld = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .roleChild(heldOnly, canSpawnAgent: true), workspaceId: nil,
      preloaded: heldCat, config: .emptyAvailable)
    XCTAssertTrue(outHeld.sections[0].text.contains("## Skill"), "MCP 公開境界と一致")
    XCTAssertFalse(outHeld.sections.contains { $0.kind == .skills }, "保留スキルは一覧に出さない")
    XCTAssertEqual(outHeld.sections.last?.text, "# あなたの役割: held-worker\n\nadopted")

    // 3. 採用済み role が再走査で失効/別層切替されても、ツール節と採用本文は保ち一覧のみ空にする。
    let staleRepoRole = HarnessRoleDefinition(
      identity: .init(name: "worker", source: .repository),
      prompt: "pinned-repo", allowedSkills: ["s1"], allowedRoles: ["worker"])
    let outStale = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .roleChild(staleRepoRole, canSpawnAgent: true), workspaceId: nil,
      preloaded: heldCat,
      config: .emptyAvailable)
    XCTAssertTrue(outStale.sections[0].text.contains("## Skill"))
    XCTAssertTrue(outStale.sections[0].text.contains("## Agent"))
    XCTAssertFalse(outStale.sections.contains { $0.kind == .skills || $0.kind == .roles })
    XCTAssertEqual(outStale.sections.last?.text, "# あなたの役割: worker\n\npinned-repo")
  }

  /// 一覧の保留参照除外・`description` 単一行 500 スカラー無害化・利用不可役割プレビュー理由・
  /// および非空不正 `tabCwd` の fail-closed（`workspaceRootPath` 非フォールバック）を守る。
  func testListsExcludeHeldSanitizeDescriptionsAndRejectUnavailableOrBadTabCwd() throws {
    let base = TestScratch.caseDir.appendingPathComponent("lists-badcwd", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try TempGitRepo.place(at: repo)
    let longDesc = "line1\n\tline2 " + String(repeating: "a", count: 600)
    try writeSkill(
      at: userRoot.appendingPathComponent("skills/ok-skill"), name: "ok-skill", desc: longDesc)
    try writeSkill(
      at: repo.appendingPathComponent(".orbe/skills/pending"), name: "pending", desc: "untrusted")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/lead.md"),
      yaml: "description: lead role\nallowed-skills: [ok-skill, pending]\n", body: "lead")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/wait-only.md"),
      yaml: "description: wait\nallowed-skills: [pending]\n", body: "wait")
    try writeRole(
      at: repo.appendingPathComponent(".orbe/roles/lead.md"),
      yaml: "description: repo lead\n", body: "repo")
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
    XCTAssertFalse(skillsText.contains("pending"))

    let rolesText = try XCTUnwrap(root.sections.first { $0.kind == .roles }?.text)
    XCTAssertTrue(rolesText.contains("- lead: lead role（指定できるスキル: ok-skill）"))
    XCTAssertTrue(rolesText.hasSuffix("- wait-only: wait"), "全スキル保留なら括弧ごと省略")

    assertUnavailableRoleAndBadTabCwd(repo: repo, userRoot: userRoot, store: store)
  }

  private func assertUnavailableRoleAndBadTabCwd(
    repo: URL, userRoot: URL, store: HarnessConfigStore
  ) {
    let snap = store.snapshot()
    let repoCat = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil,
      userRoot: userRoot, config: snap)
    let badRole = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .role(.init(name: "lead", source: .repository)),
      workspaceId: nil, catalog: repoCat, config: snap)
    XCTAssertEqual(badRole.roleUnavailableReason, "リポジトリ層の役割「lead」は未信頼のため利用できません。")
    XCTAssertFalse(badRole.sections[0].text.contains("## Skill"))
    XCTAssertFalse(badRole.sections[0].text.contains("## Agent"))
    XCTAssertFalse(
      badRole.sections.contains {
        if case .roleBody = $0.kind { return true }
        return $0.kind == .skills || $0.kind == .roles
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
    try writeRole(
      at: userRoot.appendingPathComponent("roles/helper.md"), yaml: "description: h\n", body: "hb")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/worker.md"),
      yaml: "description: w\nallowed-skills: [alpha]\nallowed-roles: [helper]\n",
      body: "  r1\r\nr2  ")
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
      try store.setTrust(
        scope: target.scope, kind: .instructionFile, name: entry.file.rawValue,
        digestSHA256: try XCTUnwrap(entry.digestSHA256))
    }
    return FullFixture(base: base, userRoot: userRoot, repo: repo, store: store)
  }

  func writeSkill(at dir: URL, name: String, desc: String) throws {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let yamlDesc =
      desc.hasPrefix("\"") ? desc : "|\n  " + desc.replacingOccurrences(of: "\n", with: "\n  ")
    try Data("---\nname: \(name)\ndescription: \(yamlDesc)\n---\nbody\n".utf8)
      .write(to: dir.appendingPathComponent("SKILL.md"))
  }

  func loadRuntime(
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID?,
    userRoot: URL,
    config: HarnessConfigSnapshot
  ) -> HarnessCatalogLoader.RuntimeLoadResult {
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: tabCwd, workspaceRootPath: workspaceRootPath)
    return HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: effectivePath, workspaceId: workspaceId, config: config)
  }

  func writeRole(at file: URL, yaml: String, body: String) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\n\(yaml)---\n\(body)".utf8).write(to: file)
  }
}
