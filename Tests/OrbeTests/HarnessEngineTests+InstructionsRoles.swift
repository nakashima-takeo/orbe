import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実 `HarnessHubRegistry(configStore:)` + `HarnessLiveContextProvider` 経路で、
/// リポジトリ層役割の未信頼拒否→リポジトリ信頼付与後の起動（`roleSource == .repository` 永続化）→
/// 信頼取消後の新規起動および休止子 `Agent(resume:)` 拒否
/// （同名のユーザー層の役割が併置されても差し替わらないことを含む）と、
/// 役割とスキルを同時に指定した起動での拒否理由の順序を守る。
extension HarnessEngineTests {
  private typealias RoleSupport = HarnessEngineTestSupport

  func testLiveRepositoryRoleTrustRevokeAndResumeBlocksUserLayerSubstitution() throws {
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

    let scope = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: fx.repo.path)).scope
    try configStore.setRepositoryTrust(scope: scope)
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

    // 2. 信頼取消直後（再接続なし）: 新規 repo-only・休止子 s2/s3 の resume とも拒否（ユーザー層非すり替え）。
    XCTAssertTrue(try configStore.revokeRepositoryTrust(scope: scope))
    try assertRepoRolesBlockedAfterRevoke(hub: hub, startTurn: 5)
  }

  /// 役割とスキルを同時に指定した起動では、役割の不在をスキル名の不正より先に返し、役割が有効なときに限り
  /// スキルを評価する。
  func testLiveProviderReportsMissingRoleBeforeInvalidSkillName() throws {
    let userRoot = TestScratch.caseDir.appendingPathComponent("order/home", isDirectory: true)
    let repo = TestScratch.caseDir.appendingPathComponent("order/repo", isDirectory: true)
    for dir in [userRoot, repo] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try Data(#"{"worker": {"description": "worker"}}"#.utf8)
      .write(to: userRoot.appendingPathComponent("roles.json"))
    let provider = HarnessLiveContextProvider(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: RoleSupport.defaultWorkspaceId,
      userRoot: { userRoot }, configSnapshot: { .emptyAvailable })

    guard
      case .roleUnavailable = provider.resolveRoleForStart(name: "missing", skillName: "Bad Skill")
    else { return XCTFail("役割の不在を先に返す") }
    guard
      case .skillUnavailable = provider.resolveRoleForStart(name: "worker", skillName: "Bad Skill")
    else { return XCTFail("有効な役割ではスキル名の不正を返す") }
  }

  private struct LiveRepoRoleFixture {
    let userRoot: URL
    let repo: URL
  }

  private func makeLiveRepoRoleFixture() throws -> LiveRepoRoleFixture {
    let base = TestScratch.caseDir.appendingPathComponent("live-roles", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    let repoLayer = repo.appendingPathComponent(".orbe", isDirectory: true)
    for dir in [userRoot, repoLayer] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try Data(
      #"{"shared": {"description": "user shared", "instructions": "user-shared-body"}}"#.utf8
    ).write(to: userRoot.appendingPathComponent("roles.json"))
    try Data(
      #"""
      {
        "repo-only": {"description": "repo only", "instructions": "repo-only-v1"},
        "shared": {"description": "repo shared", "instructions": "repo-shared-v1"}
      }
      """#.utf8
    ).write(to: repoLayer.appendingPathComponent("roles.json"))
    return LiveRepoRoleFixture(userRoot: userRoot, repo: repo)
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

  private func assertRepoRolesBlockedAfterRevoke(hub: HarnessHub, startTurn: Int) throws {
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
      beforeRejects + 3, "新規 repo-only・休止子 s2/s3 resume の全 3 件が拒否される")
    XCTAssertNil(hub.sessionSnapshot(id: "s4"), "新規子セッションを生成しない")
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.isConnected, false)
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s3")?.isConnected, false,
      "同名ユーザー層併置の休止子 s3 もユーザー層へすり替えて再接続しない")
  }
}
