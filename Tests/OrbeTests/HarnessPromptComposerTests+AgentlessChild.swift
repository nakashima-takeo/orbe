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
}
