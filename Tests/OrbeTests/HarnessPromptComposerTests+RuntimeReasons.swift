import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessPromptComposerTests {
  private struct AgentReasonCase {
    let identity: HarnessAgentIdentity
    let expected: String
    let note: String
  }

  func testPreviewAgentUnavailableReasonsMatchRuntimeResume() throws {
    let base = TestScratch.caseDir.appendingPathComponent("runtime-reasons", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    try ExtensionCatalogFixture.agent(in: userRoot, "over", description: "u", body: "u")
    try ExtensionCatalogFixture.agent(
      in: repo.appendingPathComponent(".orbe"), "over", description: "r")
    try ExtensionCatalogFixture.agent(
      in: repo.appendingPathComponent(".orbe"), "repo-only", description: "repo only")
    let store = HarnessConfigStore.open()
    defer { store.close() }
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path))

    let untrustedCases = [
      AgentReasonCase(
        identity: .init(name: "repo-only", source: .repository),
        expected: "リポジトリが信頼されていないため、リポジトリ層のエージェント「repo-only」は継続できません。",
        note: "未信頼リポジトリのエージェントは継続できない"),
      AgentReasonCase(
        identity: .init(name: "ghost", source: .user),
        expected: "エージェント「ghost」が見つかりません。", note: "どの層にもないエージェント"),
    ]
    try assertReasons(untrustedCases, userRoot: userRoot, repo: repo, config: store.snapshot())

    try store.setRepositoryTrust(scope: target.scope)
    let trustedCases = [
      AgentReasonCase(
        identity: .init(name: "over", source: .user),
        expected: "ユーザー層のエージェント「over」はリポジトリ層の定義に切り替わっているため継続できません。",
        note: "信頼済みリポジトリの同名定義へはすり替えない"),
      AgentReasonCase(
        identity: .init(name: "repo-only", source: .user),
        expected: "ユーザー層のエージェント「repo-only」はリポジトリ層の定義に切り替わっているため継続できません。",
        note: "ユーザー層にない名前もリポジトリ層の定義へすり替えない"),
    ]
    try assertReasons(trustedCases, userRoot: userRoot, repo: repo, config: store.snapshot())
  }

  private func assertReasons(
    _ cases: [AgentReasonCase], userRoot: URL, repo: URL, config: HarnessConfigSnapshot
  ) throws {
    let catalog = loadRuntime(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: nil, userRoot: userRoot,
      config: config)
    for item in cases {
      let preview = HarnessPromptComposer.previewRuntime(
        kind: .claude, target: .agent(item.identity), workspaceId: nil, catalog: catalog,
        config: config)
      XCTAssertEqual(preview.agentUnavailableReason, item.expected, item.note)
      guard case .unavailable(let reason) = catalog.runtime.resolveAgentForResume(item.identity)
      else { return XCTFail("\(item.identity.name): 実行時も継続できない") }
      XCTAssertEqual(reason, preview.agentUnavailableReason, item.note)
    }
  }
}
