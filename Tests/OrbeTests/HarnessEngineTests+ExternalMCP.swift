import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 外部 MCP サーバーが親の新規接続・子の接続・別 CLI へのハンドオフのすべてで `orbeharness`・`orbecontrol` と並んで送られ、
/// 送らなかったサーバーが接続ログと境界ログに名前と理由だけで残ること、カタログの設定変更が次の接続に反映される
/// ことを、本物の `orbe-fake-acp` 越しに守る。
///
/// 壊れると何が起きるか: 経路によって外部ツールが使えたり使えなかったりする、HTTP 非対応の CLI へ送って
/// セッション起動が失敗する、除外に気づけない、秘匿値が会話 DB へ残る、`mcp.json` を置いても接続されない、
/// 信頼を取り消したリポジトリや無効化したプラグインのコマンドが起動し続ける。
extension HarnessEngineTests {
  func testExternalMCPServersJoinEveryConnectionPathAndExclusionsAreLogged() throws {
    typealias Support = HarnessEngineTestSupport
    let provider = StubHarnessContextProvider()
    provider.mcpServers = HarnessResolvedMCPServers(
      servers: [
        HarnessACPMCPServer(
          name: "ext-tool", command: "/bin/cat", args: [], env: [.init(name: "SECRET", value: "s")]),
        .http(name: "ext-http", url: "https://example.com/mcp"),
      ],
      excluded: [.init(name: "missing", reason: .commandNotFound)])
    let claudeDump = TestScratch.caseDir.appendingPathComponent("claude.json").path
    let codexDump = TestScratch.caseDir.appendingPathComponent("codex.json").path
    let launcher = Support.fakeLauncher(argsByKind: [
      .claude: ["--dump-session", claudeDump], .codex: ["--mcp-http", "--dump-session", codexDump],
    ])
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, launcher: launcher, contextProvider: provider, store: store))
    }
    defer { Support.shutdown(hub) }

    XCTAssertEqual(
      try Self.sentServerNames(claudeDump), ["orbeharness", "orbecontrol", "ext-tool"])
    let bothExcluded: [HarnessExcludedMCPServer] = [
      .init(name: "ext-http", reason: .httpUnsupported),
      .init(name: "missing", reason: .commandNotFound),
    ]
    XCTAssertEqual(Self.connectedEntries(hub, "s1").last?.excludedMCPServers, bothExcluded)

    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say child-ok"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(Self.connectedEntries(hub, "s2").first?.excludedMCPServers, bothExcluded)
    pumpMain(
      until: { hub.parentHandoffBlocker == nil }, timeout: Support.timeout,
      "子のアダプタの停止が終わり、親 CLI を切り替えられる")

    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .cliDefault, origin: .manual)
    }
    guard case .switched(kind: .codex, _) = result else { return XCTFail("\(result)") }
    let sent = try XCTUnwrap(
      HarnessTestSupport.readJSON(atPath: codexDump)["params"]?["mcpServers"]?.arrayValue)
    XCTAssertEqual(
      sent.compactMap { $0["name"]?.stringValue },
      ["orbeharness", "orbecontrol", "ext-tool", "ext-http"])
    XCTAssertEqual(sent.last?["type"]?.stringValue, "http")
    XCTAssertEqual(sent.last?["headers"], .array([]))
    let handoff = try XCTUnwrap(HarnessParentHandoffTestSupport.parentHandoffEntries(in: hub).last)
    XCTAssertEqual(handoff.excludedMCPServers, [.init(name: "missing", reason: .commandNotFound)])

    XCTAssertEqual(provider.mcpSearchPaths.count, 3)
    XCTAssertTrue(
      provider.mcpSearchPaths.allSatisfy { $0 == "/usr/bin:/bin" }, "アダプタの子プロセスが受け取る PATH で探す")
    let saved = try store.loadConversation(id: hub.conversationId)
    XCTAssertEqual(saved.sessions.first?.entries, hub.entries(forSession: "s1"))
    let persisted = try XCTUnwrap(
      String(data: try JSONEncoder().encode(saved.sessions.first?.entries), encoding: .utf8))
    XCTAssertFalse(
      persisted.contains("SECRET") || persisted.contains("example.com"), "秘匿値と URL は保存しない")
  }

  /// 本物の `HarnessLiveContextProvider` がカタログの外部 MCP サーバーを接続へ渡し、リポジトリの信頼取消と
  /// プラグインの無効化が、休止子の再接続を含む次の接続から反映される。
  func testLiveCatalogServersFollowTrustRevokeAndPluginDisableOnNextConnection() throws {
    typealias Support = HarnessEngineTestSupport
    let userRoot = TestScratch.caseDir.appendingPathComponent("home", isDirectory: true)
    let repo = TestScratch.caseDir.appendingPathComponent("repo", isDirectory: true)
    try ExtensionCatalogFixture.mcp(
      in: userRoot, #"{"mcpServers": {"home-tool": {"command": "/bin/cat"}}}"#)
    try ExtensionCatalogFixture.mcp(
      in: userRoot.appendingPathComponent("plugins/kit"),
      #"{"mcpServers": {"kit-tool": {"command": "/bin/cat"}}}"#)
    try ExtensionCatalogFixture.mcp(
      in: repo.appendingPathComponent(".orbe"),
      #"{"mcpServers": {"repo-tool": {"command": "/bin/cat"}}}"#)
    let configStore = HarnessConfigStore.open()
    defer { configStore.close() }
    let scope = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path)).scope
    try configStore.setRepositoryTrust(scope: scope)
    let registry = HarnessHubRegistry(configStore: configStore, userRoot: { userRoot })
    defer { Support.shutdownAll(registry) }
    let hub = try openLiveHub(
      registry: registry, cwd: repo.path, workspaceId: Support.defaultWorkspaceId)

    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!session-info"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == false }, timeout: Support.timeout,
      "子が休止する")
    XCTAssertEqual(
      try sessionInfoServerNames(hub, "s2"),
      ["orbeharness", "orbecontrol", "home-tool", "kit-tool", "repo-tool"])

    XCTAssertTrue(try configStore.revokeRepositoryTrust(scope: scope))
    try configStore.setPluginEnabled(false, for: "kit", scope: .global)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!session-info"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == false }, timeout: Support.timeout,
      "再開した子が休止する")
    XCTAssertEqual(
      try sessionInfoServerNames(hub, "s2"), ["orbeharness", "orbecontrol", "home-tool"])
  }

  /// `!session-info` の応答から、そのセッションが ACP で受け取った `mcpServers` の名前を取り出す。
  private func sessionInfoServerNames(_ hub: HarnessHub, _ sessionId: String) throws -> [String]? {
    let raw = lastMessage(in: hub, sessionId: sessionId)
    let json = try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)), "session-info: \(raw)")
    return json["mcpServers"]?.arrayValue?.compactMap { $0["name"]?.stringValue }
  }

  private static func sentServerNames(_ dumpPath: String) throws -> [String]? {
    try HarnessTestSupport.readJSON(atPath: dumpPath)["params"]?["mcpServers"]?.arrayValue?
      .compactMap { $0["name"]?.stringValue }
  }

  private static func connectedEntries(_ hub: HarnessHub, _ sessionId: String)
    -> [HarnessConnectedEntry]
  {
    hub.entries(forSession: sessionId).compactMap { entry in
      if case .connected(let info) = entry { return info }
      return nil
    }
  }
}
