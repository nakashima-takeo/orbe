import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 役割なしの子・役割ありの子・深さ上限の子に合成するプロンプトの節構成を守る。
///
/// 壊れると何が起きるか: 役割なしの子が `Agent` の新しい引数や `ListModels` を知らずに起動先を指定できない、
/// 役割ありの子へ `role` を省略できると案内する、深さ上限の子へ使えないツールを案内する。
extension HarnessPromptComposerTests {
  func testRolelessChildComposesChildGuidanceAndAgentToolsUntilDepthLimit() throws {
    let base = TestScratch.caseDir.appendingPathComponent("roleless-child", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/s1"), name: "s1", desc: "user skill")
    try writeRole(
      at: userRoot.appendingPathComponent("roles/worker.md"), yaml: "description: d\n", body: "w")
    let catalog = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil, userRoot: userRoot,
      config: .emptyAvailable)

    let spawning = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .rolelessChild(canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    let spawningBase = spawning.sections[0].text
    XCTAssertTrue(spawningBase.contains("役割を指定せずに起動された子セッション"))
    XCTAssertTrue(spawningBase.contains("## Skill"))
    XCTAssertTrue(spawningBase.contains("## Agent"))
    XCTAssertTrue(spawningBase.contains("## ListModels"))
    XCTAssertTrue(spawningBase.contains("`role` を省略すると役割なしの子セッションを起動します。"))
    XCTAssertFalse(spawningBase.contains("親セッションからは使用できません"))
    XCTAssertTrue(spawning.sections.contains { $0.kind == .skills })
    XCTAssertTrue(spawning.sections.contains { $0.kind == .roles })
    XCTAssertFalse(spawningBase.contains("# あなたの役割"))

    let deepest = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .rolelessChild(canSpawnAgent: false), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    let deepestBase = deepest.sections[0].text
    XCTAssertTrue(deepestBase.contains("## Skill"))
    XCTAssertFalse(deepestBase.contains("## Agent"))
    XCTAssertFalse(deepestBase.contains("## ListModels"))
    XCTAssertFalse(deepest.sections.contains { $0.kind == .roles }, "起動できない子へ役割一覧を出さない")

    let lead = HarnessRoleDefinition(
      identity: .init(name: "lead", source: .user), prompt: "lead", allowedSkills: [],
      allowedRoles: ["worker"])
    let roleChild = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .roleChild(lead, canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    let roleChildBase = roleChild.sections[0].text
    XCTAssertTrue(roleChildBase.contains("`role` は省略できません。"))
    XCTAssertTrue(roleChildBase.contains("## ListModels"))
    XCTAssertFalse(roleChildBase.contains("役割を指定せずに起動された子セッション"))
    let roleChildAtLimit = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .roleChild(lead, canSpawnAgent: false), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertFalse(roleChildAtLimit.sections[0].text.contains("## Agent"))
    XCTAssertFalse(roleChildAtLimit.sections.contains { $0.kind == .roles })
  }
}
