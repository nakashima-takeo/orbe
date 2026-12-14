import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `HarnessHubRegistry(configStore:)` + `HarnessLiveContextProvider` 経路で、
/// リポジトリ層役割の未信頼拒否→信頼付与起動（`roleSource == .repository` 永続化）→
/// 改変・信頼取消後の新規起動および休止子 `Agent(resume:)` 拒否（同名ユーザー層併置時の非すり替え含む）を守る。
extension HarnessEngineTests {
  private typealias RoleSupport = HarnessEngineTestSupport

  func testLiveRepositoryRoleTrustTamperRevokeAndResumeBlocksUserLayerSubstitution() throws {
    let fx = try makeLiveRepoRoleFixture()
    let convStore = HarnessConversationStore.open()
    let configStore = HarnessConfigStore.open()
    defer {
      convStore.close()
      configStore.close()
    }
    let registry = HarnessHubRegistry(
      store: convStore, configStore: configStore, userRoot: { fx.userRoot })
    defer { RoleSupport.shutdownAll(registry) }
    let hub = try openLiveHub(
      registry: registry, cwd: fx.repo.path, workspaceId: RoleSupport.defaultWorkspaceId)

    // 1. リポジトリ専有役割: 未信頼時は起動拒否 → 信頼付与直後に roleSource == .repository で起動。
    hub.submitHuman(
      try RoleSupport.toolLine("Agent", ["role": "repo-only", "prompt": "!session-info"]))
    RoleSupport.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(countRejectedTools(in: hub, tool: "Agent", reason: .roleUnavailable), 1)
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))

    let scope = try trustRepoRole(
      name: "repo-only", userRoot: fx.userRoot, repo: fx.repo, configStore: configStore)
    _ = try trustRepoRole(
      name: "shared", userRoot: fx.userRoot, repo: fx.repo, configStore: configStore)
    try startAndVerifyRepoRoleChild(
      hub: hub, convStore: convStore,
      spec: .init(
        role: "repo-only", childId: "s2", expectedBody: "repo-only-v1", forbiddenBody: nil,
        targetOutcomes: 3))
    try startAndVerifyRepoRoleChild(
      hub: hub, convStore: convStore,
      spec: .init(
        role: "shared", childId: "s3", expectedBody: "repo-shared-v1",
        forbiddenBody: "user-shared-body", targetOutcomes: 5))

    // 2. 1 バイト改変直後（再接続なし）: 新規 repo-only・休止子 s2/s3 の resume とも拒否（ユーザー層非すり替え）。
    try Data("---\ndescription: repo only\n---\nrepo-only-v2\n".utf8).write(to: fx.repoOnly)
    try Data("---\ndescription: repo shared\n---\nrepo-shared-v2\n".utf8).write(to: fx.repoShared)
    try assertRepoRolesBlockedAfterInvalidation(hub: hub, startTurn: 5, label: "1 バイト改変")

    // 3. 元本文へ戻して信頼取消直後も同様に新規・休止子 resume（同名ユーザー層併置含む）が拒否される。
    try Data("---\ndescription: repo only\n---\nrepo-only-v1\n".utf8).write(to: fx.repoOnly)
    try Data("---\ndescription: repo shared\n---\nrepo-shared-v1\n".utf8).write(to: fx.repoShared)
    XCTAssertTrue(try configStore.revokeTrust(scope: scope, kind: .role, name: "repo-only"))
    XCTAssertTrue(try configStore.revokeTrust(scope: scope, kind: .role, name: "shared"))
    try assertRepoRolesBlockedAfterInvalidation(hub: hub, startTurn: 6, label: "信頼取消")
  }

  private struct LiveRepoRoleFixture {
    let userRoot: URL
    let repo: URL
    let repoOnly: URL
    let repoShared: URL
  }

  private func makeLiveRepoRoleFixture() throws -> LiveRepoRoleFixture {
    let base = TestScratch.caseDir.appendingPathComponent("live-roles", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    let userShared = userRoot.appendingPathComponent("roles/shared.md")
    let repoOnly = repo.appendingPathComponent(".orbe/roles/repo-only.md")
    let repoShared = repo.appendingPathComponent(".orbe/roles/shared.md")
    try FileManager.default.createDirectory(
      at: userShared.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(
      at: repoOnly.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\ndescription: user shared\n---\nuser-shared-body\n".utf8).write(to: userShared)
    try Data("---\ndescription: repo only\n---\nrepo-only-v1\n".utf8).write(to: repoOnly)
    try Data("---\ndescription: repo shared\n---\nrepo-shared-v1\n".utf8).write(to: repoShared)
    return LiveRepoRoleFixture(
      userRoot: userRoot, repo: repo, repoOnly: repoOnly, repoShared: repoShared)
  }

  private func trustRepoRole(
    name: String, userRoot: URL, repo: URL, configStore: HarnessConfigStore
  ) throws -> HarnessRepositoryScope {
    let loaded = HarnessCatalogLoader.load(
      userRoot: userRoot, repositoryPath: repo.path, workspaceId: nil, configStore: configStore)
    let entry = try XCTUnwrap(
      loaded.full.roles.first { $0.identity.name == name && $0.identity.source == .repository })
    let scope = try XCTUnwrap(loaded.full.repositoryTarget?.scope)
    try configStore.setTrust(
      scope: scope, kind: .role, name: name, digestSHA256: try XCTUnwrap(entry.digestSHA256))
    return scope
  }

  private struct RepoRoleLaunchSpec {
    let role: String
    let childId: String
    let expectedBody: String
    let forbiddenBody: String?
    let targetOutcomes: Int
  }

  private func startAndVerifyRepoRoleChild(
    hub: HarnessHub, convStore: HarnessConversationStore, spec: RepoRoleLaunchSpec
  ) throws {
    hub.submitHuman(
      try RoleSupport.toolLine("Agent", ["role": spec.role, "prompt": "!session-info"]))
    pumpMain(
      until: {
        RoleSupport.outcomeCount(in: hub, sessionId: "s1") >= spec.targetOutcomes
          && hub.sessionSnapshot(id: spec.childId)?.isConnected == false
      },
      timeout: RoleSupport.timeout, "\(spec.childId) 起動と自動休止")
    XCTAssertEqual(hub.sessionSnapshot(id: spec.childId)?.roleSource, .repository)
    let sys = try XCTUnwrap(extractLastSessionPrompt(from: hub, sessionId: spec.childId))
    XCTAssertTrue(sys.contains(spec.expectedBody), "\(spec.role): リポジトリ層本文が注入される")
    if let forbiddenBody = spec.forbiddenBody {
      XCTAssertFalse(sys.contains(forbiddenBody), "\(spec.role): 同名ユーザー層本文は使われない")
    }
    let saved = try XCTUnwrap(try convStore.loadConversation(id: hub.conversationId))
    XCTAssertEqual(saved.sessions.first { $0.id == spec.childId }?.roleSource, .repository)
  }

  private func assertRepoRolesBlockedAfterInvalidation(
    hub: HarnessHub, startTurn: Int, label: String
  ) throws {
    let beforeRejects = countRejectedTools(in: hub, tool: "Agent", reason: .roleUnavailable)
    let calls = [
      try RoleSupport.toolLine("Agent", ["role": "repo-only", "prompt": "!session-info"]),
      try RoleSupport.toolLine("Agent", ["resume": "s2", "prompt": "!session-info"]),
      try RoleSupport.toolLine("Agent", ["resume": "s3", "prompt": "!session-info"]),
    ].joined(separator: "\n")
    hub.submitHuman(calls)
    RoleSupport.waitForOutcomes(in: hub, atLeast: startTurn + 1)
    XCTAssertEqual(
      countRejectedTools(in: hub, tool: "Agent", reason: .roleUnavailable),
      beforeRejects + 3, "\(label): 新規 repo-only・休止子 s2/s3 resume の全 3 件が拒否される")
    XCTAssertNil(hub.sessionSnapshot(id: "s4"), "\(label): 新規子セッションを生成しない")
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.isConnected, false)
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s3")?.isConnected, false,
      "\(label): 同名ユーザー層併置の休止子 s3 もユーザー層へすり替えて再接続しない")
  }
}
