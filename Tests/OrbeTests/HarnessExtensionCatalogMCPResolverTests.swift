import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessExtensionCatalogMCPResolverTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }
  private var orbe: URL { repo.appendingPathComponent(".orbe") }

  func testTrustedRepositoryStandaloneOverridesUserAndBrokenDefinitionKeepsUser() throws {
    try Fixture.mcp(
      in: home, #"{"mcpServers": {"a": {"command": "user-a"}, "b": {"command": "user-b"}}}"#)
    try Fixture.mcp(
      in: orbe, #"{"mcpServers": {"a": {"command": "repo-a"}, "b": {"command": "x", "cwd": "/"}}}"#)

    let trusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))
    XCTAssertEqual(commands(trusted.runtime), ["a": "repo-a", "b": "user-b"])
    XCTAssertEqual(
      trusted.full.userStandalone.mcpServers.map { [$0.isActive, $0.overrideStatus == .none] },
      [[false, false], [true, true]])

    let untrusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false))
    XCTAssertEqual(
      commands(untrusted.runtime), ["a": "user-a", "b": "user-b"], "未信頼の .orbe/ は実行しない")
    XCTAssertEqual(
      untrusted.full.repositoryStandalone?.mcpServers.map(\.overrideStatus),
      [.overrideCandidate, .overrideCandidate])
    XCTAssertEqual(untrusted.full.repositoryStandalone?.mcpServers.map(\.isActive), [false, false])
  }

  func testSameNamedServersShareOneConnectionOrTakeThePluginName() throws {
    try Fixture.mcp(in: home, server("chat", "https://chat.example.com"))
    try Fixture.mcp(
      in: orbe.appendingPathComponent("plugins/team"), server("tickets", "https://team.example.com")
    )
    try Fixture.mcp(
      in: Fixture.registeredFolder("alpha", for: home),
      #"""
      {"mcpServers": {
        "chat": {"type": "http", "url": "https://chat.example.com"},
        "tickets": {"type": "http", "url": "https://user.example.com"}
      }}
      """#)
    for name in ["beta", "off"] {
      try Fixture.mcp(
        in: Fixture.registeredFolder(name, for: home), server("tickets", "https://user.example.com")
      )
    }
    try Fixture.mcp(
      in: Fixture.registeredFolder("gamma", for: home), server("alpha_tickets", "https://g.example")
    )

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true, disabled: ["off"]))

    XCTAssertEqual(
      urls(catalog.runtime),
      [
        "chat": "https://chat.example.com", "tickets": "https://team.example.com",
        "alpha_tickets": "https://user.example.com",
        "gamma_alpha_tickets": "https://g.example",
      ], "リポジトリ層・登録したプラグインの順に名前を決める")
    XCTAssertEqual(connectedNames("alpha", in: catalog), ["chat", "alpha_tickets"])
    XCTAssertEqual(
      connectedNames("beta", in: catalog), ["alpha_tickets"], "同じ定義は、先に接続した名前を共有する")
    XCTAssertEqual(connectedNames("off", in: catalog), [nil])
    XCTAssertEqual(catalog.plugin("beta", .user)?.mcpServers.map(\.isActive), [true])
  }

  func testNewRegistrationKeepsTheNamesAlreadyInUse() throws {
    let location = { (id: String) in
      HarnessRegisteredPluginLocation(
        id: id, folder: Fixture.registeredFolder(id, for: self.home).path)
    }
    for id in ["a", "z"] {
      try Fixture.mcp(
        in: Fixture.registeredFolder(id, for: home), server("search", "https://\(id).example.com"))
    }

    let runtime = loadExtensionCatalog(
      userRoot: home, repository: nil,
      policy: .available(
        isRepositoryTrusted: false, registeredPlugins: [location("z"), location("a")],
        disabledPlugins: [])
    ).runtime

    XCTAssertEqual(
      urls(runtime), ["search": "https://z.example.com", "a_search": "https://a.example.com"])
  }

  func testConnectionNameStaysWithinTheLimitAndUnique() throws {
    let long = String(repeating: "s", count: HarnessIdentifier.maxMCPServerNameBytes)
    for id in ["a", "b", "c"] {
      try Fixture.mcp(
        in: Fixture.registeredFolder(id, for: home), server(long, "https://\(id).example.com"))
    }
    let names = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false)
    ).runtime.mcpServers.map(\.name)

    XCTAssertEqual(Set(names).count, 3)
    XCTAssertTrue(names.allSatisfy(HarnessIdentifier.isValidMCPServerName))
  }

  func testBareCommandsResolveAgainstGivenSearchPathAndUnresolvedAreExcluded() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin")
    try Fixture.executable(at: bin.appendingPathComponent("mytool"))
    try Fixture.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "found": {"command": "mytool", "args": ["x"], "env": {"K": "v"}},
        "gone": {"command": "no-such-tool-orbe"},
        "web": {"type": "http", "url": "https://example.com/mcp"}
      }}
      """#)
    let runtime = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false)
    ).runtime

    let root = Fixture.canonicalPath(home)
    let resolved = runtime.resolveMCPServers(searchPATH: "/nonexistent:\(bin.path)")
    XCTAssertEqual(
      resolved.servers,
      [
        HarnessACPMCPServer(
          name: "found", command: bin.appendingPathComponent("mytool").path, args: ["x"],
          env: [.init(name: "K", value: "v")] + rootVariables(root)),
        .http(name: "web", url: "https://example.com/mcp"),
      ])
    XCTAssertEqual(resolved.excluded, [.init(name: "gone", reason: .commandNotFound)])
    XCTAssertEqual(
      runtime.resolveMCPServers(searchPATH: nil).excluded.map(\.name), ["found", "gone"],
      "PATH の無い環境では裸コマンドを送らない")
  }

  func testStdioServersReceivePackageRootAsPluginRootEnvironment() throws {
    let kit = Fixture.registeredFolder("kit", for: home)
    try Fixture.executable(at: kit.appendingPathComponent("bin/server"))
    try Fixture.mcp(
      in: kit,
      #"""
      {"mcpServers": {
        "local": {"command": "${PLUGIN_ROOT}/bin/server",
                  "env": {"A": "1", "PLUGIN_ROOT": "/elsewhere", "Z": "2"}},
        "web": {"type": "http", "url": "https://example.com/mcp", "headers": {"X-Key": "1"}}
      }}
      """#)
    try Fixture.mcp(in: home, #"{"mcpServers": {"solo": {"command": "/usr/bin/env"}}}"#)
    let runtime = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false)
    ).runtime

    let kitRoot = Fixture.canonicalPath(kit)
    XCTAssertEqual(
      runtime.resolveMCPServers(searchPATH: nil).servers,
      [
        HarnessACPMCPServer(
          name: "local", command: "\(kitRoot)/bin/server", args: [],
          env: [.init(name: "A", value: "1"), .init(name: "Z", value: "2")]
            + rootVariables(kitRoot)),
        HarnessACPMCPServer(
          name: "solo", command: "/usr/bin/env", args: [],
          env: rootVariables(Fixture.canonicalPath(home))),
        .http(
          name: "web", url: "https://example.com/mcp", headers: [.init(name: "X-Key", value: "1")]),
      ])
    guard case .stdio(_, _, let env) = runtime.mcpServers.first?.transport else {
      return XCTFail("local は stdio")
    }
    XCTAssertEqual(
      env.first { $0.name == "PLUGIN_ROOT" }?.value, "/elsewhere", "定義の env は書き換えない")
  }

  private func rootVariables(_ root: String) -> [HarnessACPMCPServer.EnvEntry] {
    ["CLAUDE_PLUGIN_ROOT", "CURSOR_PLUGIN_ROOT", "PLUGIN_ROOT"].map {
      .init(name: $0, value: root)
    }
  }

  private func server(_ name: String, _ url: String) -> String {
    #"{"mcpServers": {"\#(name)": {"type": "http", "url": "\#(url)"}}}"#
  }

  private func connectedNames(
    _ plugin: String, in catalog: HarnessExtensionCatalog
  ) -> [String?]? {
    catalog.plugin(plugin, .user)?.mcpServers.map(\.connectedName)
  }

  private func urls(_ runtime: HarnessExtensionRuntimeView) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: runtime.mcpServers.compactMap { server in
        guard case .http(let url, _) = server.transport else { return nil }
        return (server.name, url)
      })
  }

  private func commands(_ runtime: HarnessExtensionRuntimeView) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: runtime.mcpServers.compactMap { server in
        guard case .stdio(.bareCommand(let command), _, _) = server.transport else { return nil }
        return (server.name, command)
      })
  }
}
