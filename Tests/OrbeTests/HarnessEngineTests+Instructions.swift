import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessHubRegistry` による `HarnessLiveContextProvider` 自動動的結線、linked worktree 間の
/// 指示・方針共有と workspace 独立、ID 指定再開時のプロンプト更新、明示 `contextProvider` 優先、
/// および `/スキル`・`Skill` ツール・`Agent(skill:)` 3 経路へのリポジトリ信頼の即時反映を
/// 本物の `orbe-fake-acp`・`orbe-mcp`・SQLite 越しに守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `configStore` 付きレジストリで `openNew` / `openResumed(conversationId:)` に動的プロバイダが
  /// 自動注入され、実 ACP 受信 `systemPrompt` がプレビューと一致し、linked worktree 共有・
  /// workspace 独立・再開反映・明示プロバイダ優先・`configStore == nil` 互換を満たす。
  func testRegistryLiveWiringInjectsSystemPromptAcrossLinkedWorktreesAndResume() throws {
    let fx = try makeLiveWorktreeFixture()
    defer {
      fx.convStore.close()
      fx.configStore.close()
    }
    let registry = HarnessHubRegistry(
      store: fx.convStore, configStore: fx.configStore, userRoot: { fx.userRoot })
    defer { Support.shutdownAll(registry) }

    let hubMain = try openLiveHub(registry: registry, cwd: fx.mainRepo.path, workspaceId: fx.wsA)
    let mainSnap = fx.configStore.snapshot()
    let mainCat = loadLiveCatalog(
      userRoot: fx.userRoot, repo: fx.mainRepo, workspaceId: fx.wsA, config: mainSnap)
    let expectedMain = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: fx.wsA, catalog: mainCat, config: mainSnap
    ).text
    XCTAssertEqual(try fetchSystemPromptText(in: hubMain, sessionId: "s1", turn: 1), expectedMain)

    // 別 linked worktree + 別 workspace: リポジトリ共通指示/方針は共有、workspace 指示は独立。
    let hubLinked = try openLiveHub(registry: registry, cwd: fx.linkedWt.path, workspaceId: fx.wsB)
    let linkedPrompt = try XCTUnwrap(
      fetchSystemPromptText(in: hubLinked, sessionId: "s1", turn: 1))
    XCTAssertTrue(linkedPrompt.contains("repo-shared"))
    XCTAssertTrue(linkedPrompt.contains("team-rule-v1"))
    XCTAssertTrue(linkedPrompt.contains("ws-b-only"))
    XCTAssertFalse(linkedPrompt.contains("ws-a-only"))

    // 指示更新後に shutdown → conversationId 指定再開で最新 systemPrompt が注入される。
    let convId = hubMain.conversationId
    try fx.configStore.setInstruction("global-v2", scope: .global)
    Support.awaitMainVoid { await registry.shutdown(conversationId: convId) }
    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: convId,
        options: HarnessHubResumeOptions(
          adapterLauncher: Support.fakeLauncher(),
          relayBinaryPath: HarnessTestSupport.orbeMcpPath,
          processTiming: HarnessTestSupport.shortTiming))
    }
    let resumedPrompt = try XCTUnwrap(fetchSystemPromptText(in: resumed, sessionId: "s1", turn: 2))
    let resumedSnap = fx.configStore.snapshot()
    let resumedCat = loadLiveCatalog(
      userRoot: fx.userRoot, repo: fx.mainRepo, workspaceId: fx.wsA, config: resumedSnap)
    let expectedResumed = HarnessPromptComposer.previewRuntime(
      kind: .claude, target: .root, workspaceId: fx.wsA, catalog: resumedCat, config: resumedSnap
    ).text
    XCTAssertEqual(resumedPrompt, expectedResumed, "再開時も保存済み cwd/workspaceId でプレビュー一致")
    XCTAssertTrue(resumedPrompt.contains("global-v2"))
    XCTAssertTrue(resumedPrompt.contains("ws-a-only"))
    XCTAssertFalse(resumedPrompt.contains("global-v1"))

    try assertSharedRuleTamperAndRevokeExcludeFromLivePrompt(fx: fx, registry: registry)

    try assertExplicitAndEmptyProviderPrecedence(
      registry: registry, cwd: fx.mainRepo.path, workspaceId: fx.wsA)
  }

  /// `/スキル`・`Skill` ツール・`Agent(skill:)` の 3 経路に絶対パス `スキルのディレクトリ` 付き本文が
  /// 届き、リポジトリの信頼付与・信頼取消が再接続なしで即時反映され、付属ファイルの変更では信頼が失効せず、
  /// 休止子の `Agent(resume:)` 再接続時に最新プロンプトが再合成されることを守る。
  func testLiveSkillThreePathsAndImmediateRepositoryTrustReflection() throws {
    let fx = try makeLiveSkillFixture()
    let configStore = HarnessConfigStore.open()
    defer { configStore.close() }
    let registry = HarnessHubRegistry(configStore: configStore, userRoot: { fx.userRoot })
    defer { Support.shutdownAll(registry) }
    let hub = try openLiveHub(
      registry: registry, cwd: fx.repo.path, workspaceId: Support.defaultWorkspaceId)

    // 1. リポジトリ未信頼時は 3 経路とも利用不可（/check は展開されず素通し）。
    hub.submitHuman("/check\n!echo")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(lastMessage(in: hub, sessionId: "s1"), "/check\n!echo", "未信頼は展開しない")
    let badCalls = [
      try Support.toolLine("Skill", ["skill": "check"]),
      try Support.toolLine("Agent", ["role": "worker", "skill": "check", "prompt": "!say no"]),
    ].joined(separator: "\n")
    hub.submitHuman(badCalls)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(countRejectedTools(in: hub, tool: "Skill", reason: .skillUnavailable), 1)
    XCTAssertEqual(countRejectedTools(in: hub, tool: "Agent", reason: .skillUnavailable), 1)

    // 2. リポジトリの信頼付与直後（再接続なし）に 3 経路すべてが開通し、絶対パス付き共通書式が届く。
    // 付属ファイルの変更ではリポジトリの信頼は失効しない。
    let (scope, expectedDir) = try trustRepoSkill(
      name: "check", userRoot: fx.userRoot, repo: fx.repo, configStore: configStore)
    try Data("v2\n".utf8).write(to: fx.refFile)
    try assertThreePathsDeliverSkillBody(hub: hub, expectedDir: expectedDir)

    // 3. リポジトリの信頼取消が再接続なしで即時反映される。
    XCTAssertTrue(try configStore.revokeRepositoryTrust(scope: scope))
    try assertSkillBlockedNow(hub: hub, startTurn: 5, label: "信頼取消")

    // 4. 休止した子 s2 は次回 Agent(resume:) 再接続時に更新後ローカル指示を反映する。
    try configStore.setInstruction("child-resume-note", scope: .global)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!session-info"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 9
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "s2 resume と再休止")
    let resumedChildSys = try XCTUnwrap(extractLastSessionPrompt(from: hub, sessionId: "s2"))
    XCTAssertTrue(resumedChildSys.contains("child-resume-note"))
  }
}

extension HarnessEngineTests {
  private struct LiveWorktreeFixture {
    let userRoot: URL
    let mainRepo: URL
    let linkedWt: URL
    let wsA: UUID
    let wsB: UUID
    let convStore: HarnessConversationStore
    let configStore: HarnessConfigStore
  }

  private struct LiveSkillFixture {
    let userRoot: URL
    let repo: URL
    let refFile: URL
  }

  private func makeLiveWorktreeFixture() throws -> LiveWorktreeFixture {
    let base = TestScratch.caseDir.appendingPathComponent("live-wire", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let mainRepo = base.appendingPathComponent("main", isDirectory: true)
    try TempGitRepo.place(at: mainRepo)
    let linkedWt = base.appendingPathComponent("linked", isDirectory: true)
    XCTAssertTrue(
      GitRunner.shared.runSync(
        ["worktree", "add", "-q", linkedWt.path, "-b", "feat/live"], cwd: mainRepo.path
      ).isSuccess)
    try Data("team-rule-v1".utf8).write(to: mainRepo.appendingPathComponent("CLAUDE.md"))
    try Data("team-rule-v1".utf8).write(to: linkedWt.appendingPathComponent("CLAUDE.md"))

    let wsA = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
    let wsB = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!
    let convStore = HarnessConversationStore.open()
    let configStore = HarnessConfigStore.open()
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: mainRepo.path))
    let commonDir = try XCTUnwrap(target.gitCommonDir)
    try configStore.setInstruction("global-v1", scope: .global)
    try configStore.setInstruction("repo-shared", scope: .repository(commonDir))
    try configStore.setInstruction("ws-a-only", scope: .workspace(wsA))
    try configStore.setInstruction("ws-b-only", scope: .workspace(wsB))
    try configStore.setSharedInstructionPolicy(
      .orbeAppend, file: .claudeMd, agent: .claude, scope: .repository(target.scope))
    let shared = HarnessSharedInstructionLoader.loadForCLI(
      .claude, target: target, config: configStore.snapshot())
    try configStore.setSharedInstructionTrust(
      scope: target.scope, file: .claudeMd,
      digestSHA256: try XCTUnwrap(shared.entries[0].digestSHA256))
    return LiveWorktreeFixture(
      userRoot: userRoot, mainRepo: mainRepo, linkedWt: linkedWt,
      wsA: wsA, wsB: wsB, convStore: convStore, configStore: configStore)
  }

  private func makeLiveSkillFixture() throws -> LiveSkillFixture {
    let base = TestScratch.caseDir.appendingPathComponent("live-skills", isDirectory: true)
    let userRoot = base.appendingPathComponent("home", isDirectory: true)
    let repo = base.appendingPathComponent("repo", isDirectory: true)
    let skillDir = repo.appendingPathComponent(".orbe/skills/check", isDirectory: true)
    let refFile = skillDir.appendingPathComponent("references/note.txt")
    try FileManager.default.createDirectory(
      at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\nname: check\ndescription: repo check\n---\n手順本文\n".utf8)
      .write(to: skillDir.appendingPathComponent("SKILL.md"))
    try Data("v1\n".utf8).write(to: refFile)
    try FileManager.default.createDirectory(at: userRoot, withIntermediateDirectories: true)
    try Data(#"{"worker": {"description": "worker", "instructions": "子の役割本文"}}"#.utf8)
      .write(to: userRoot.appendingPathComponent("roles.json"))
    return LiveSkillFixture(userRoot: userRoot, repo: repo, refFile: refFile)
  }

  func loadLiveCatalog(
    userRoot: URL, repo: URL, workspaceId: UUID?, config: HarnessConfigSnapshot
  ) -> HarnessExtensionRuntimeLoadResult {
    HarnessExtensionCatalogLoader.loadRuntime(
      userRoot: userRoot, repositoryPath: repo.path,
      policyForTarget: { config.extensionCatalogPolicy(target: $0, workspaceId: workspaceId) })
  }

  func openLiveHub(
    registry: HarnessHubRegistry,
    cwd: String,
    workspaceId: UUID,
    contextProvider: HarnessContextProvider? = nil
  ) throws -> HarnessHub {
    try Support.awaitMain {
      try await registry.openNew(
        HarnessHubOptions(
          cwd: cwd, workspaceId: workspaceId, kind: .claude,
          adapterLauncher: Support.fakeLauncher(), contextProvider: contextProvider,
          relayBinaryPath: HarnessTestSupport.orbeMcpPath,
          processTiming: HarnessTestSupport.shortTiming))
    }
  }

  private func assertSharedRuleTamperAndRevokeExcludeFromLivePrompt(
    fx: LiveWorktreeFixture, registry: HarnessHubRegistry
  ) throws {
    let claudeMd = fx.mainRepo.appendingPathComponent("CLAUDE.md")
    try Data("team-rule-v2".utf8).write(to: claudeMd)
    let tamperedHub = try openLiveHub(
      registry: registry, cwd: fx.mainRepo.path, workspaceId: fx.wsA)
    let tamperedPrompt = try XCTUnwrap(
      fetchSystemPromptText(in: tamperedHub, sessionId: "s1", turn: 1))
    XCTAssertFalse(tamperedPrompt.contains("team-rule-v1"), "改変後は旧 CLAUDE.md 本文が含まれない")
    XCTAssertFalse(tamperedPrompt.contains("team-rule-v2"), "1 バイト改変された CLAUDE.md は即除外される")

    try Data("team-rule-v1".utf8).write(to: claudeMd)
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: fx.mainRepo.path))
    XCTAssertTrue(
      try fx.configStore.revokeSharedInstructionTrust(scope: target.scope, file: .claudeMd)
    )
    let revokedHub = try openLiveHub(
      registry: registry, cwd: fx.mainRepo.path, workspaceId: fx.wsA)
    let revokedPrompt = try XCTUnwrap(
      fetchSystemPromptText(in: revokedHub, sessionId: "s1", turn: 1))
    XCTAssertFalse(revokedPrompt.contains("team-rule-v1"), "信頼取消後は CLAUDE.md が即除外される")
  }

  private func assertExplicitAndEmptyProviderPrecedence(
    registry: HarnessHubRegistry, cwd: String, workspaceId: UUID
  ) throws {
    let custom = StubHarnessContextProvider()
    custom.systemPromptPrefix = "explicit-override"
    let hubCustom = try openLiveHub(
      registry: registry, cwd: cwd, workspaceId: workspaceId, contextProvider: custom)
    XCTAssertEqual(
      try fetchSystemPromptText(in: hubCustom, sessionId: "s1", turn: 1), "explicit-override")

    let plainRegistry = HarnessHubRegistry()
    defer { Support.shutdownAll(plainRegistry) }
    let hubEmpty = try openLiveHub(registry: plainRegistry, cwd: cwd, workspaceId: workspaceId)
    XCTAssertNil(try fetchSystemPromptText(in: hubEmpty, sessionId: "s1", turn: 1))
  }

  private func trustRepoSkill(
    name: String, userRoot: URL, repo: URL, configStore: HarnessConfigStore
  ) throws -> (HarnessRepositoryScope, String) {
    let scope = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path)).scope
    try configStore.setRepositoryTrust(scope: scope)
    let loaded = loadLiveCatalog(
      userRoot: userRoot, repo: repo, workspaceId: nil, config: configStore.snapshot())
    let skill = try XCTUnwrap(loaded.runtime.skills.first { $0.name.rawValue == name })
    XCTAssertEqual(skill.source, .repository)
    XCTAssertTrue(skill.directoryPath.hasPrefix("/"))
    return (scope, skill.directoryPath)
  }

  private func assertThreePathsDeliverSkillBody(hub: HarnessHub, expectedDir: String) throws {
    hub.submitHuman("/check !echo")
    Support.waitForOutcomes(in: hub, atLeast: 3)
    let slashOut = lastMessage(in: hub, sessionId: "s1")
    XCTAssertTrue(slashOut.hasPrefix("スキル: check\nスキルのディレクトリ: \(expectedDir)\n"))
    XCTAssertTrue(slashOut.contains("\n\n手順本文\n\n## 引数\n\n!echo"))

    let childPrompt = "!echo\n!say __TOOLS__\n!tool-list\n!say __INFO__\n!session-info"
    let okCalls = [
      try Support.toolLine("Skill", ["skill": "check", "args": "arg-tool"]),
      try Support.toolLine("Agent", ["role": "worker", "skill": "check", "prompt": childPrompt]),
    ].joined(separator: "\n")
    hub.submitHuman(okCalls)
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 5
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
      },
      timeout: Support.timeout, "Skill ツールと子 s2 完了・自動休止")
    let s1Msgs = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(s1Msgs.contains("スキルのディレクトリ: \(expectedDir)"), "Skill 応答に絶対パス")
    XCTAssertTrue(s1Msgs.contains("## 引数\n\narg-tool"))

    let s2Msg = lastMessage(in: hub, sessionId: "s2")
    XCTAssertTrue(s2Msg.hasPrefix("スキル: check\nスキルのディレクトリ: \(expectedDir)\n"))
    XCTAssertTrue(s2Msg.contains("\n\n手順本文\n\n## 依頼内容\n\n"))
    let toolsRange = try XCTUnwrap(s2Msg.range(of: "__TOOLS__", options: .backwards))
    let infoRange = try XCTUnwrap(s2Msg.range(of: "__INFO__", options: .backwards))
    XCTAssertTrue(
      s2Msg[toolsRange.upperBound..<infoRange.lowerBound].contains(
        "tools: Skill,Agent,ListModels,AskParent,AskUserQuestion"))
    let childSys1 = try XCTUnwrap(parseSystemPromptJSON(String(s2Msg[infoRange.upperBound...])))
    XCTAssertTrue(childSys1.contains("## Skill"))
    XCTAssertTrue(childSys1.contains("## Agent"), "MCP 公開境界と一致")
  }

  private func assertSkillBlockedNow(hub: HarnessHub, startTurn: Int, label: String) throws {
    let beforeSkill = countRejectedTools(in: hub, tool: "Skill", reason: .skillUnavailable)
    let beforeAgent = countRejectedTools(in: hub, tool: "Agent", reason: .skillUnavailable)
    hub.submitHuman("/check\n!echo")
    Support.waitForOutcomes(in: hub, atLeast: startTurn + 1)
    XCTAssertEqual(lastMessage(in: hub, sessionId: "s1"), "/check\n!echo", "\(label): /check 非展開")
    let blocked = [
      try Support.toolLine("Skill", ["skill": "check"]),
      try Support.toolLine("Agent", ["role": "worker", "skill": "check", "prompt": "!say no"]),
    ].joined(separator: "\n")
    hub.submitHuman(blocked)
    Support.waitForOutcomes(in: hub, atLeast: startTurn + 2)
    XCTAssertEqual(
      countRejectedTools(in: hub, tool: "Skill", reason: .skillUnavailable),
      beforeSkill + 1, "\(label): Skill ツール拒否")
    XCTAssertEqual(
      countRejectedTools(in: hub, tool: "Agent", reason: .skillUnavailable),
      beforeAgent + 1, "\(label): Agent(skill:) 拒否")
  }

  private func fetchSystemPromptText(
    in hub: HarnessHub, sessionId: String, turn: Int
  ) throws -> String? {
    hub.submitHuman("!session-info")
    Support.waitForOutcomes(in: hub, sessionId: sessionId, atLeast: turn)
    return try extractLastSessionPrompt(from: hub, sessionId: sessionId)
  }

  func extractLastSessionPrompt(from hub: HarnessHub, sessionId: String) throws -> String? {
    try parseSystemPromptJSON(lastMessage(in: hub, sessionId: sessionId))
  }

  private func parseSystemPromptJSON(_ raw: String) throws -> String? {
    let json = try XCTUnwrap(
      HarnessJSONValue.parse(line: Data(raw.utf8))?.objectValue, "session-info JSON: \(raw)")
    return json["systemPrompt"]?["content"]?.arrayValue?.first?["text"]?.stringValue
  }

  func lastMessage(in hub: HarnessHub, sessionId: String) -> String {
    for entry in hub.entries(forSession: sessionId).reversed() {
      if case .message(let text) = entry { return text }
    }
    return ""
  }

  func countRejectedTools(
    in hub: HarnessHub, tool: String, reason: HarnessToolRejectReason
  ) -> Int {
    hub.entries(forSession: "s1").reduce(into: 0) { count, entry in
      if case .toolRejected(tool: tool, _, reason: reason) = entry { count += 1 }
    }
  }
}
