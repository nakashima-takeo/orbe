import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPromptComposerTests {
  func testAgentlessChildComposesChildGuidanceAndAgentToolsUntilDepthLimit() throws {
    let base = TestScratch.caseDir.appendingPathComponent("agentless-child", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try writeSkill(at: userRoot.appendingPathComponent("skills/s1"), name: "s1", desc: "user skill")
    try ExtensionCatalogFixture.agent(in: userRoot, "worker", description: "d", body: "w")
    let catalog = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil, userRoot: userRoot,
      config: .emptyAvailable)

    let spawning = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: nil, canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    let spawningBase = spawning.sections[0].text
    XCTAssertTrue(spawningBase.contains("エージェントを指定せずに起動された子セッション"))
    XCTAssertTrue(spawningBase.contains("## Skill"))
    XCTAssertTrue(spawningBase.contains("## Agent"))
    XCTAssertTrue(spawningBase.contains("## ListModels"))
    XCTAssertTrue(spawningBase.contains("`agent` は「起動できるエージェント」から選び、省略するとエージェント指定なしの子セッションを起動します。"))
    XCTAssertFalse(spawningBase.contains("親セッションからは使用できません"))
    XCTAssertTrue(spawning.sections.contains { $0.kind == .skills })
    XCTAssertTrue(spawning.sections.contains { $0.kind == .agents })
    XCTAssertFalse(spawningBase.contains("# エージェントの指示"))

    let deepest = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: nil, canSpawnAgent: false), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    let deepestBase = deepest.sections[0].text
    XCTAssertTrue(deepestBase.contains("## Skill"))
    XCTAssertFalse(deepestBase.contains("## Agent"))
    XCTAssertFalse(deepestBase.contains("## ListModels"))
    XCTAssertFalse(deepest.sections.contains { $0.kind == .agents }, "起動できない子へエージェント一覧を出さない")

    let lead = HarnessAgentDefinition(
      identity: .init(name: "lead", source: .user), instructions: "lead")
    let agentChild = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: lead, canSpawnAgent: true), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    let agentChildBase = agentChild.sections[0].text
    XCTAssertTrue(
      agentChildBase.contains("`agent` は「起動できるエージェント」から選び、省略するとエージェント指定なしの子セッションを起動します。"))
    XCTAssertTrue(agentChildBase.contains("## ListModels"))
    XCTAssertFalse(agentChildBase.contains("エージェントを指定せずに起動された子セッション"))
    let agentChildAtLimit = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: lead, canSpawnAgent: false), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertFalse(agentChildAtLimit.sections[0].text.contains("## Agent"))
    XCTAssertFalse(agentChildAtLimit.sections.contains { $0.kind == .agents })
  }
}
