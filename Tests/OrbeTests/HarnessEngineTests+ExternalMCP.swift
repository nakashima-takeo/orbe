import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessEngineTests {
  func testExternalMCPServersJoinEveryConnectionPathAndExclusionsAreLogged() throws {
    prepareControlSocket()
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
      until: { hub.parentHandoffBlocker == nil && !hub.isRootTurnActive }, timeout: Support.timeout,
      "子の CLI の回収が終わり、親を切り替えられる")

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

  func testLiveCatalogServersFollowPluginDisableAndRevokedTrustOnNextConnection() throws {
    prepareControlSocket()
    typealias Support = HarnessEngineTestSupport
    let userRoot = TestScratch.caseDir.appendingPathComponent("home", isDirectory: true)
    let repo = TestScratch.caseDir.appendingPathComponent("repo", isDirectory: true)
    try ExtensionCatalogFixture.mcp(
      in: userRoot, #"{"mcpServers": {"home-tool": {"command": "/bin/cat"}}}"#)
    try ExtensionCatalogFixture.mcp(
      in: ExtensionCatalogFixture.registeredFolder("kit", for: userRoot),
      #"{"mcpServers": {"kit-tool": {"command": "/bin/cat"}}}"#)
    try ExtensionCatalogFixture.mcp(
      in: repo.appendingPathComponent(".orbe"),
      #"{"mcpServers": {"repo-tool": {"command": "/bin/cat"}}}"#)
    let configStore = HarnessConfigStore.open()
    defer { configStore.close() }
    for plugin in ExtensionCatalogFixture.registeredPlugins(for: userRoot) {
      try configStore.saveRegisteredPlugin(plugin)
    }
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

    try configStore.setPluginEnabled(false, for: "kit", scope: .global)
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!session-info"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == false }, timeout: Support.timeout,
      "再開した子が休止する")
    XCTAssertEqual(
      try sessionInfoServerNames(hub, "s2"),
      ["orbeharness", "orbecontrol", "home-tool", "repo-tool"])

    XCTAssertTrue(try configStore.revokeRepositoryTrust(scope: scope))
    let connections = Self.connectedEntries(hub, "s2").count
    hub.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!session-info"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 6)
    XCTAssertEqual(
      Self.connectedEntries(hub, "s2").count, connections, "信頼を失った場所では子を再接続しない")
  }

  func testPluginServersKeepTheNamesOfTheConnectionInUse() throws {
    typealias Support = HarnessEngineTestSupport
    let userRoot = TestScratch.caseDir.appendingPathComponent("home", isDirectory: true)
    let repo = TestScratch.caseDir.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    for (plugin, command) in [("alpha", "/bin/cat"), ("beta", "/bin/echo")] {
      let folder = ExtensionCatalogFixture.registeredFolder(plugin, for: userRoot)
      try ExtensionCatalogFixture.mcp(
        in: folder, #"{"mcpServers": {"tickets": {"command": "\#(command)"}}}"#)
      try ExtensionCatalogFixture.skill(in: folder, "run")
    }
    let configStore = HarnessConfigStore.open()
    defer { configStore.close() }
    func registerFolders() throws {
      for plugin in ExtensionCatalogFixture.registeredPlugins(for: userRoot)
      where configStore.registeredPlugin(plugin.id) == nil {
        try configStore.saveRegisteredPlugin(plugin)
      }
    }
    try registerFolders()
    try configStore.setRepositoryTrust(
      scope: XCTUnwrap(HarnessRepositoryTarget.resolve(path: repo.path)).scope)
    let registry = HarnessHubRegistry(configStore: configStore, userRoot: { userRoot })
    defer { Support.shutdownAll(registry) }
    let hub = try openLiveHub(
      registry: registry, cwd: repo.path, workspaceId: Support.defaultWorkspaceId)
    let renamed = "プラグイン「beta」の MCP サーバー「tickets」は、この会話では「beta_tickets」という名前です。"

    try configStore.setPluginEnabled(false, for: "alpha", scope: .global)
    let gamma = ExtensionCatalogFixture.registeredFolder("gamma", for: userRoot)
    try ExtensionCatalogFixture.mcp(
      in: gamma, #"{"mcpServers": {"notes": {"command": "/bin/cat"}}}"#)
    try ExtensionCatalogFixture.skill(in: gamma, "run")
    try registerFolders()

    hub.submitHuman("/beta:run !echo")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertTrue(lastMessage(in: hub, sessionId: "s1").hasPrefix(renamed), "接続したときの名前を伝える")
    hub.submitHuman("/gamma:run !echo")
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertTrue(
      lastMessage(in: hub, sessionId: "s1").hasPrefix(
        "プラグイン「gamma」の MCP サーバー「notes」は、この会話では接続していません。次の接続から使えます。"))
    hub.submitHuman(try Support.toolLine("Skill", ["skill": "beta:run"]))
    Support.waitForOutcomes(in: hub, atLeast: 3)
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("tool Skill ok: \(renamed)"))

    hub.submitHuman(try Support.toolLine("Agent", ["skill": "beta:run", "prompt": "!echo"]))
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    let child = lastMessage(in: hub, sessionId: "s2")
    XCTAssertTrue(child.hasPrefix("スキル: beta:run\n"), "新しい接続の名前では、注記が要らない: \(child)")
    pumpMain(
      until: { hub.parentHandoffBlocker == nil && !hub.isRootTurnActive }, timeout: Support.timeout,
      "子の CLI の回収が終わり、親を切り替えられる")

    let outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    _ = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .cliDefault, origin: .manual)
    }
    hub.submitHuman("/beta:run !echo")
    Support.waitForOutcomes(in: hub, atLeast: outcomes + 1)
    let switched = lastMessage(in: hub, sessionId: "s1")
    XCTAssertTrue(switched.hasPrefix("スキル: beta:run\n"), "切り替えた後も、新しい接続の名前を使う: \(switched)")
  }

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
