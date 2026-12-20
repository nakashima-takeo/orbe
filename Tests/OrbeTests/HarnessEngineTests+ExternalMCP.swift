import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 外部 MCP サーバーが親の新規接続・子の接続・別 CLI へのハンドオフのすべてで `orbeharness` と並んで送られ、
/// 送らなかったサーバーが接続ログと境界ログに名前と理由だけで残ることを、本物の `orbe-fake-acp` 越しに守る。
///
/// 壊れると何が起きるか: 経路によって外部ツールが使えたり使えなかったりする、HTTP 非対応の CLI へ送って
/// セッション起動が失敗する、除外に気づけない、秘匿値が会話 DB へ残る。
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

    XCTAssertEqual(try Self.sentServerNames(claudeDump), ["orbeharness", "ext-tool"])
    let bothExcluded: [HarnessExcludedMCPServer] = [
      .init(name: "ext-http", reason: .httpUnsupported),
      .init(name: "missing", reason: .commandNotFound),
    ]
    XCTAssertEqual(Self.connectedEntries(hub, "s1").last?.excludedMCPServers, bothExcluded)

    hub.submitHuman(try Support.toolLine("Agent", ["prompt": "!say child-ok"]))
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(Self.connectedEntries(hub, "s2").first?.excludedMCPServers, bothExcluded)
    pumpMain(
      until: { hub.sessionSnapshot(id: "s2")?.isConnected == false }, timeout: Support.timeout,
      "子が休止する")

    let result = try Support.awaitMain {
      await hub.handoffRoot(to: .codex, model: .cliDefault, origin: .manual)
    }
    guard case .switched(kind: .codex, _) = result else { return XCTFail("\(result)") }
    let sent = try XCTUnwrap(
      HarnessTestSupport.readJSON(atPath: codexDump)["params"]?["mcpServers"]?.arrayValue)
    XCTAssertEqual(
      sent.compactMap { $0["name"]?.stringValue }, ["orbeharness", "ext-tool", "ext-http"])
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
