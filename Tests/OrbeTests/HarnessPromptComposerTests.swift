import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessPromptComposer` と `HarnessPromptTemplate` の合成順・実行時/プレビュー一致・
/// 空見出し省略・ツール節と接続採用済み役割の整合・未信頼リポジトリ除外一覧・`description` 無害化・
/// 利用不可役割プレビュー・不正 `tabCwd` の fail-closed を守る。
///
/// 壊れると何が起きるか: プレビューと実送信プロンプトが食い違う、指示の追記順が崩れる、
/// 未信頼リポジトリのスキルや共有ファイルがプロンプトへ漏れる、または子のツール説明と
/// MCP 登録境界が不一致になりエージェントが未公開ツールを呼び続ける。
@MainActor
final class HarnessPromptComposerTests: OrbeTestCase {
  private static let wsId = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!

  /// 実行時合成とプレビューの完全一致、固定追記順、改行正規化/トリム、会話の workspace の ID の案内、
  /// および空層・非 git・`workspaceId == nil`・DB 利用不可時の省略を守る。
  func testRuntimeAndPreviewMatchOrderHeadingsAndOmitEmptyLayers() throws {
    let fx = try makeFullFixture()
    defer { fx.store.close() }
    let snap = fx.store.snapshot()

    let loaded = loadRuntime(
      tabCwd: fx.repo.path, workspaceRootPath: fx.repo.path,
      workspaceId: Self.wsId, userRoot: fx.userRoot, config: snap)
    let rootRuntime = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .root(role: nil), workspaceId: Self.wsId, preloaded: loaded,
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
      instructions: "  r1\r\nr2  ")
    let childRuntime = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(role: childRole, canSpawnAgent: true), workspaceId: Self.wsId,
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

  /// 役割を持つ親には、役割なしの親の内容を変えずに、役割の指示だけを末尾に足す。
  func testRootWithRoleAppendsOnlyTheRoleInstructions() throws {
    let fx = try makeFullFixture()
    defer { fx.store.close() }
    let snap = fx.store.snapshot()
    let loaded = loadRuntime(
      tabCwd: fx.repo.path, workspaceRootPath: fx.repo.path,
      workspaceId: Self.wsId, userRoot: fx.userRoot, config: snap)
    func compose(role: HarnessRoleDefinition?) -> HarnessSystemPromptPreview {
      HarnessPromptComposer.composeForRuntime(
        kind: .claude, session: .root(role: role), workspaceId: Self.wsId, preloaded: loaded,
        config: snap)
    }
    let role = HarnessRoleDefinition(
      identity: .init(name: "worker", source: .user), instructions: "r1")

    let sections = compose(role: role).sections

    XCTAssertEqual(Array(sections.dropLast()), compose(role: nil).sections)
    XCTAssertEqual(sections.last?.kind, .roleBody(role.identity))
    XCTAssertEqual(sections.last?.body, "r1")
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

  /// ベーステンプレートの結合契約（`orbeharness`・`HarnessDeliveryKind` 8 種・境界タグ・親の `AskParent` 不可）と、
  /// 子実行時合成が接続時に採用した役割の定義を正本とし、ツール節・一覧を MCP 公開境界と一致させることを守る。
  func testTemplateContractsAndAdoptedChildRoleAuthoritativeness() throws {
    let base = TestScratch.caseDir.appendingPathComponent("adopted-role", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/s1"), name: "s1", desc: "user skill")
    try writeRoles(
      in: userRoot, #"{"worker": {"description": "d", "instructions": "disk-body"}}"#)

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

    // 1. 採用済みの役割の指示が空なら役割の節を出さず、ディスク上の指示も使わない。
    let blank = HarnessRoleDefinition(
      identity: .init(name: "worker", source: .user), instructions: "   ")
    let outBlank = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(role: blank, canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertTrue(outBlank.sections[0].text.contains("## Skill"), "役割ありの子にも Skill を公開する")
    XCTAssertTrue(outBlank.sections[0].text.contains("## Agent"))
    XCTAssertFalse(outBlank.sections[0].text.contains("親セッションからは使用できません"))
    XCTAssertTrue(outBlank.sections.contains { $0.kind == .skills })
    XCTAssertTrue(outBlank.sections.contains { $0.kind == .roles })
    XCTAssertFalse(
      outBlank.sections.contains {
        if case .roleBody = $0.kind { return true }
        return false
      }, "空の指示は役割の節を出さない")
    XCTAssertFalse(outBlank.text.contains("disk-body"))

    // 2. 深さ上限の役割ありの子は Agent の節と役割の一覧を持たず、スキルの一覧は保つ。
    let deepest = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(role: blank, canSpawnAgent: false), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertTrue(deepest.sections[0].text.contains("## Skill"))
    XCTAssertFalse(deepest.sections[0].text.contains("## Agent"))
    XCTAssertTrue(deepest.sections.contains { $0.kind == .skills })
    XCTAssertFalse(deepest.sections.contains { $0.kind == .roles })

    // 3. 採用済みの役割が再走査で失効・別層へ切り替わっても、ツール節と採用時の指示を保つ。
    let staleRepoRole = HarnessRoleDefinition(
      identity: .init(name: "worker", source: .repository), instructions: "pinned-repo")
    let outStale = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(role: staleRepoRole, canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertTrue(outStale.sections[0].text.contains("## Skill"))
    XCTAssertTrue(outStale.sections[0].text.contains("## Agent"))
    XCTAssertEqual(outStale.sections.last?.text, "# あなたの役割: worker\n\npinned-repo")
  }

  /// `orbecontrol` の案内は、そのサーバーを会話へ送るときだけ出ることを守る。
  func testControlServerGuidanceAppearsOnlyWhenServerIsSent() {
    for isSent in [true, false] {
      let text = HarnessPromptTemplate.render(
        mode: .root, hasAgentTool: false, hasControlServer: isSent, workspaceId: Self.wsId)
      XCTAssertEqual(text.contains(HarnessControlMCPServer.serverName), isSent, "送る: \(isSent)")
      XCTAssertEqual(text.contains("ジョブ（定期実行や自動化）"), isSent, "送る: \(isSent)")
    }
  }

  /// 一覧の未信頼リポジトリ除外・`description` 単一行無害化・利用不可役割プレビュー理由・
  /// および非空不正 `tabCwd` の fail-closed（`workspaceRootPath` 非フォールバック）を守る。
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
    try writeRoles(
      in: userRoot,
      #"{"lead": {"description": "lead role", "instructions": "lead"}, "wait-only": {"description": "wait"}}"#
    )
    try writeRoles(
      in: repo.appendingPathComponent(".orbe"),
      #"{"lead": {"description": "repo lead", "instructions": "repo"}}"#)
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

    let rolesText = try XCTUnwrap(root.sections.first { $0.kind == .roles }?.text)
    XCTAssertTrue(rolesText.contains("- lead: lead role"))
    XCTAssertTrue(rolesText.hasSuffix("- wait-only: wait"))
    XCTAssertFalse(rolesText.contains("repo lead"), "未信頼リポジトリの役割は一覧に出さない")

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
    XCTAssertEqual(
      badRole.roleUnavailableReason, "リポジトリが信頼されていないため、リポジトリ層の役割「lead」は継続できません。")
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
    try writeRoles(
      in: userRoot,
      #"""
      {
        "helper": {"description": "h", "instructions": "hb"},
        "worker": {"description": "w", "instructions": "  r1\r\nr2  "}
      }
      """#
    )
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
  ) -> HarnessExtensionRuntimeLoadResult {
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: tabCwd, workspaceRootPath: workspaceRootPath)
    return HarnessExtensionCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: effectivePath,
      policyForTarget: { config.extensionCatalogPolicy(target: $0, workspaceId: workspaceId) })
  }

  /// `<packageRoot>/roles.json` を書く。
  func writeRoles(in packageRoot: URL, _ json: String) throws {
    try FileManager.default.createDirectory(at: packageRoot, withIntermediateDirectories: true)
    try Data(json.utf8).write(to: packageRoot.appendingPathComponent("roles.json"))
  }
}
