import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  private typealias AgentSupport = HarnessEngineTestSupport

  func testLiveRepositoryAgentTrustRevokeAndResumeBlocksUserLayerSubstitution() throws {
    let fx = try makeLiveRepoAgentFixture()
    let convStore = HarnessConversationStore.open()
    let configStore = HarnessConfigStore.open()
    defer {
      convStore.close()
      configStore.close()
    }
    let registry = HarnessHubRegistry(
      store: convStore, configStore: configStore, userRoot: { fx.userRoot })
    defer { AgentSupport.shutdownAll(registry) }
    let scope = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: fx.repo.path)).scope
    try configStore.setRepositoryTrust(scope: scope)
    let hub = try openLiveHub(
      registry: registry, cwd: fx.repo.path, workspaceId: AgentSupport.defaultWorkspaceId)

    XCTAssertTrue(try configStore.revokeRepositoryTrust(scope: scope))
    hub.submitHuman(
      try AgentSupport.toolLine("Agent", ["agent": "repo-only", "prompt": "!session-info"]))
    AgentSupport.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(countRejectedTools(in: hub, tool: "Agent", reason: .agentUnavailable), 1)
    XCTAssertNil(hub.sessionSnapshot(id: "s2"))

    try configStore.setRepositoryTrust(scope: scope)
    try startAndVerifyRepoAgentChild(
      hub: hub, convStore: convStore,
      spec: .init(
        agent: "repo-only", childId: "s2", expectedBody: "repo-only-v1", forbiddenBody: nil,
        targetOutcomes: 3))
    try startAndVerifyRepoAgentChild(
      hub: hub, convStore: convStore,
      spec: .init(
        agent: "shared", childId: "s3", expectedBody: "repo-shared-v1",
        forbiddenBody: "user-shared-body", targetOutcomes: 5))

    XCTAssertTrue(try configStore.revokeRepositoryTrust(scope: scope))
    try assertRepoAgentsBlockedAfterRevoke(hub: hub, startTurn: 5)
  }

  func testLiveProviderReportsMissingAgentBeforeInvalidSkillName() throws {
    let userRoot = TestScratch.caseDir.appendingPathComponent("order/home", isDirectory: true)
    let repo = TestScratch.caseDir.appendingPathComponent("order/repo", isDirectory: true)
    for dir in [userRoot, repo] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try ExtensionCatalogFixture.agent(in: userRoot, "worker", description: "worker")
    let provider = HarnessLiveContextProvider(
      tabCwd: repo.path, workspaceRootPath: repo.path, workspaceId: AgentSupport.defaultWorkspaceId,
      userRoot: { userRoot }, configSnapshot: { .emptyAvailable })

    guard
      case .agentUnavailable = provider.resolveAgentForStart(
        name: "missing", skillName: "Bad Skill")
    else { return XCTFail("エージェントの不在を先に返す") }
    guard
      case .skillUnavailable = provider.resolveAgentForStart(name: "worker", skillName: "Bad Skill")
    else { return XCTFail("有効なエージェントではスキル名の不正を返す") }
  }

  func testDefinitionsTellWhereThePathVariablesInTheirBodiesPoint() throws {
    let userRoot = TestScratch.caseDir.appendingPathComponent("variables/home", isDirectory: true)
    let kit = ExtensionCatalogFixture.registeredFolder("kit", for: userRoot)
    let body = "${CLAUDE_PLUGIN_ROOT}/bin/run と ${CLAUDE_SKILL_DIR}/notes.md を使う。"
    try ExtensionCatalogFixture.skill(in: kit, "run", body: body)
    try ExtensionCatalogFixture.agent(in: kit, "lead", body: body)
    try ExtensionCatalogFixture.skill(in: userRoot, "solo", body: body)
    let config = HarnessConfigSnapshot(
      isAvailable: true, unavailableReason: nil,
      extensions: HarnessExtensionConfigState(
        registeredPlugins: ExtensionCatalogFixture.registeredPlugins(for: userRoot)))
    let provider = HarnessLiveContextProvider(
      tabCwd: nil, workspaceRootPath: userRoot.path, workspaceId: AgentSupport.defaultWorkspaceId,
      userRoot: { userRoot }, configSnapshot: { config })
    guard
      case .available(let agent, let skill?) = provider.resolveAgentForStart(
        name: "kit:lead", skillName: "kit:run"),
      case .available(let standalone) = provider.resolveSkill(name: "solo")
    else { return XCTFail("前提: スキルとエージェントを読み込める") }
    let kitRoot = ExtensionCatalogFixture.canonicalPath(kit)
    func explains(_ variable: String, as path: String, in prompt: String) -> Bool {
      prompt.components(separatedBy: "\n").contains {
        $0 != body && $0.contains("${\(variable)}") && $0.contains(path)
          && !$0.contains("\(path)/")
      }
    }

    let skillPrompt = HarnessMessages.skillToolResult(skill: skill, args: nil, mcpNames: [:])
    XCTAssertTrue(explains("CLAUDE_PLUGIN_ROOT", as: kitRoot, in: skillPrompt))
    XCTAssertTrue(explains("CLAUDE_SKILL_DIR", as: "\(kitRoot)/skills/run", in: skillPrompt))
    XCTAssertFalse(skillPrompt.contains("${CURSOR_PLUGIN_ROOT}"), "本文に無い変数は説明しない")
    XCTAssertTrue(skillPrompt.hasSuffix(body), "本文は書き換えない")

    let agentPrompt = provider.composeSystemPrompt(
      kind: .claude, session: .child(agent: agent, canSpawnAgent: true))
    XCTAssertTrue(explains("CLAUDE_PLUGIN_ROOT", as: kitRoot, in: agentPrompt))

    let standalonePrompt = HarnessMessages.skillToolResult(
      skill: standalone, args: nil, mcpNames: [:])
    XCTAssertTrue(
      explains(
        "CLAUDE_SKILL_DIR", as: ExtensionCatalogFixture.canonicalPath(userRoot) + "/skills/solo",
        in: standalonePrompt))
    XCTAssertEqual(
      standalonePrompt.components(separatedBy: "${CLAUDE_PLUGIN_ROOT}").count, 2,
      "プラグインに属さないスキルでは、プラグインのルート変数は本文にだけ現れる")
  }

  func testDefinitionsTellTheConnectedNamesOfTheirPluginServers() throws {
    let userRoot = TestScratch.caseDir.appendingPathComponent("renamed/home", isDirectory: true)
    let kit = ExtensionCatalogFixture.registeredFolder("kit", for: userRoot)
    try ExtensionCatalogFixture.mcp(
      in: userRoot, #"{"mcpServers": {"tickets": {"command": "/bin/echo"}}}"#)
    try ExtensionCatalogFixture.mcp(
      in: kit,
      #"{"mcpServers": {"tickets": {"command": "/bin/cat"}, "own": {"command": "/bin/cat"}}}"#)
    try ExtensionCatalogFixture.skill(in: kit, "run", body: "tickets を使う。")
    try ExtensionCatalogFixture.agent(in: kit, "lead", body: "tickets を使う。")
    try ExtensionCatalogFixture.skill(in: userRoot, "solo", body: "tickets を使う。")
    let config = HarnessConfigSnapshot(
      isAvailable: true, unavailableReason: nil,
      extensions: HarnessExtensionConfigState(
        registeredPlugins: ExtensionCatalogFixture.registeredPlugins(for: userRoot)))
    let provider = HarnessLiveContextProvider(
      tabCwd: nil, workspaceRootPath: userRoot.path, workspaceId: AgentSupport.defaultWorkspaceId,
      userRoot: { userRoot }, configSnapshot: { config })
    guard
      case .available(let agent, let skill?) = provider.resolveAgentForStart(
        name: "kit:lead", skillName: "kit:run"),
      case .available(let standalone) = provider.resolveSkill(name: "solo")
    else { return XCTFail("前提: スキルとエージェントを読み込める") }

    let resolved = provider.resolveMCPServers(searchPATH: nil)
    XCTAssertEqual(resolved.servers.map(\.name), ["kit_tickets", "own", "tickets"])
    let names = resolved.connectionNames
    let prompts = [
      HarnessMessages.skillToolResult(skill: skill, args: nil, mcpNames: names),
      provider.composeSystemPrompt(
        kind: .claude, session: .child(agent: agent, canSpawnAgent: true)),
    ]
    for prompt in prompts {
      XCTAssertTrue(
        prompt.contains("プラグイン「kit」の MCP サーバー「tickets」は、この会話では「kit_tickets」という名前です。"))
      XCTAssertFalse(prompt.contains("「own」は"), "名前が変わらないサーバーは伝えない")
    }
    XCTAssertFalse(
      HarnessMessages.skillToolResult(skill: standalone, args: nil, mcpNames: names)
        .contains("kit_tickets"))
  }

  private struct LiveRepoAgentFixture {
    let userRoot: URL
    let repo: URL
  }

  private func makeLiveRepoAgentFixture() throws -> LiveRepoAgentFixture {
    let base = TestScratch.caseDir.appendingPathComponent("live-agents", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    let repoLayer = repo.appendingPathComponent(".orbe", isDirectory: true)
    for dir in [userRoot, repoLayer] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    try ExtensionCatalogFixture.agent(
      in: userRoot, "shared", description: "user shared", body: "user-shared-body")
    try ExtensionCatalogFixture.agent(
      in: repoLayer, "repo-only", description: "repo only", body: "repo-only-v1")
    try ExtensionCatalogFixture.agent(
      in: repoLayer, "shared", description: "repo shared", body: "repo-shared-v1")
    return LiveRepoAgentFixture(userRoot: userRoot, repo: repo)
  }

  private struct RepoAgentLaunchSpec {
    let agent: String
    let childId: String
    let expectedBody: String
    let forbiddenBody: String?
    let targetOutcomes: Int
  }

  private func startAndVerifyRepoAgentChild(
    hub: HarnessHub, convStore: HarnessConversationStore, spec: RepoAgentLaunchSpec
  ) throws {
    hub.submitHuman(
      try AgentSupport.toolLine("Agent", ["agent": spec.agent, "prompt": "!session-info"]))
    pumpMain(
      until: {
        AgentSupport.outcomeCount(in: hub, sessionId: "s1") >= spec.targetOutcomes
          && hub.sessionSnapshot(id: spec.childId)?.isConnected == false
      },
      timeout: AgentSupport.timeout, "\(spec.childId) 起動と自動休止")
    XCTAssertEqual(hub.sessionSnapshot(id: spec.childId)?.agentSource, .repository)
    let sys = try XCTUnwrap(extractLastSessionPrompt(from: hub, sessionId: spec.childId))
    XCTAssertTrue(sys.contains(spec.expectedBody), "\(spec.agent): リポジトリ層本文が注入される")
    if let forbiddenBody = spec.forbiddenBody {
      XCTAssertFalse(sys.contains(forbiddenBody), "\(spec.agent): 同名ユーザー層本文は使われない")
    }
    let saved = try XCTUnwrap(try convStore.loadConversation(id: hub.conversationId))
    XCTAssertEqual(saved.sessions.first { $0.id == spec.childId }?.agentSource, .repository)
  }

  private func assertRepoAgentsBlockedAfterRevoke(hub: HarnessHub, startTurn: Int) throws {
    let beforeRejects = countRejectedTools(in: hub, tool: "Agent", reason: .agentUnavailable)
    let calls = [
      try AgentSupport.toolLine("Agent", ["agent": "repo-only", "prompt": "!session-info"]),
      try AgentSupport.toolLine("Agent", ["resume": "s2", "prompt": "!session-info"]),
      try AgentSupport.toolLine("Agent", ["resume": "s3", "prompt": "!session-info"]),
    ].joined(separator: "\n")
    hub.submitHuman(calls)
    AgentSupport.waitForOutcomes(in: hub, atLeast: startTurn + 1)
    XCTAssertEqual(
      countRejectedTools(in: hub, tool: "Agent", reason: .agentUnavailable),
      beforeRejects + 3, "新規 repo-only・休止子 s2/s3 resume の全 3 件が拒否される")
    XCTAssertNil(hub.sessionSnapshot(id: "s4"), "新規子セッションを生成しない")
    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.isConnected, false)
    XCTAssertEqual(
      hub.sessionSnapshot(id: "s3")?.isConnected, false,
      "同名ユーザー層併置の休止子 s3 もユーザー層へすり替えて再接続しない")
  }
}
