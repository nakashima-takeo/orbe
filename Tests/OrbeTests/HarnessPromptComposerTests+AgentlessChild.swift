import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPromptComposerTests {
  func testAgentlessChildKeepsSkillsAndListsAgentsOnlyBelowTheDepthLimit() throws {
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
    XCTAssertEqual(spawning.sections.map(\.kind), [.baseTemplate, .skills, .agents])

    let deepest = HarnessPromptComposer.composeForRuntime(
      kind: .claude, session: .child(agent: nil, canSpawnAgent: false), workspaceId: nil,
      preloaded: catalog, config: .emptyAvailable)
    XCTAssertEqual(deepest.sections.map(\.kind), [.baseTemplate, .skills])
  }

  func testChildGuidanceMatchesWhetherItHasAnAgentAndCanSpawnAgents() {
    let root = TestScratch.caseDir.path
    let catalog = loadRuntime(
      tabCwd: root, workspaceRootPath: root, workspaceId: nil,
      userRoot: TestScratch.caseDir.appendingPathComponent("home"), config: .emptyAvailable)
    let lead = HarnessAgentDefinition(
      identity: .init(name: "lead", source: .user), instructions: nil)
    func base(_ agent: HarnessAgentDefinition?, canSpawnAgent: Bool) -> String {
      HarnessPromptComposer.composeForRuntime(
        kind: .claude, session: .child(agent: agent, canSpawnAgent: canSpawnAgent),
        workspaceId: nil, preloaded: catalog, config: .emptyAvailable
      ).sections[0].text
    }
    let agentlessGuidance = "エージェントを指定せずに起動された子セッション"

    for canSpawnAgent in [true, false] {
      let label = "エージェントの起動可否: \(canSpawnAgent)"
      let agentless = base(nil, canSpawnAgent: canSpawnAgent)
      XCTAssertTrue(agentless.contains(agentlessGuidance), label)
      XCTAssertTrue(agentless.contains("## Skill"), label)
      XCTAssertEqual(agentless.contains("## Agent"), canSpawnAgent, label)
      XCTAssertEqual(
        agentless.contains("`agent` は「起動できるエージェント」から選び"), canSpawnAgent, label)
      XCTAssertEqual(agentless.contains("## ListModels"), canSpawnAgent, label)
      XCTAssertFalse(agentless.contains("親セッションからは使用できません"), label)

      let agentChild = base(lead, canSpawnAgent: canSpawnAgent)
      XCTAssertFalse(agentChild.contains(agentlessGuidance), label)
      XCTAssertEqual(agentChild.contains("## ListModels"), canSpawnAgent, label)
    }
  }
}
