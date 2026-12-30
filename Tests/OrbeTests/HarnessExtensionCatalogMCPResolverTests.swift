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

  func testCrossSourceCollisionExcludesBothAndIgnoresInactiveSources() throws {
    try Fixture.mcp(
      in: home, #"{"mcpServers": {"shared": {"command": "s"}, "solo": {"command": "s"}}}"#)
    try Fixture.mcp(
      in: home.appendingPathComponent("plugins/alpha"),
      #"""
      {"mcpServers": {
        "shared": {"command": "a"}, "own": {"command": "a"},
        "solo": {"command": "a", "disabled": true}
      }}
      """#)
    try Fixture.mcp(
      in: home.appendingPathComponent("plugins/off"), #"{"mcpServers": {"solo": {"command": "o"}}}"#
    )
    try Fixture.mcp(
      in: home.appendingPathComponent("plugins/kit"),
      #"{"mcpServers": {"own": {"command": "user"}}}"#)
    try Fixture.mcp(in: orbe.appendingPathComponent("plugins/kit"), #"{"mcpServers": {}}"#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true, disabled: ["off"]))

    XCTAssertEqual(commands(catalog.runtime), ["own": "a", "solo": "s"])
    let collision = try XCTUnwrap(catalog.runtime.mcpCollisions.first)
    XCTAssertEqual(catalog.runtime.mcpCollisions.count, 1)
    XCTAssertEqual(catalog.full.mcpCollisions, catalog.runtime.mcpCollisions)
    XCTAssertEqual(collision.serverName, "shared")
    XCTAssertEqual(
      collision.sources,
      [.init(source: .user, plugin: nil), .init(source: .user, plugin: "alpha")])
    XCTAssertEqual(collision.diagnostic.code, .mcpServerNameCollision("shared"))
    XCTAssertFalse(
      catalog.full.layerDiagnostics.contains { $0.diagnostic.code == collision.diagnostic.code })
    XCTAssertEqual(
      catalog.full.userStandalone.mcpServers.map { "\($0.server.name):\($0.isConflicted)" },
      ["shared:true", "solo:false"])
    XCTAssertEqual(
      catalog.plugin("alpha", .user)?.mcpServers.map(\.isConflicted), [false, true, false])
    XCTAssertEqual(catalog.plugin("off", .user)?.mcpServers.map(\.isActive), [false])
    XCTAssertEqual(
      catalog.plugin("kit", .user)?.mcpServers.map(\.overrideStatus), [.overriddenByRepository])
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
    let kit = home.appendingPathComponent("plugins/kit")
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

  private func commands(_ runtime: HarnessExtensionRuntimeView) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: runtime.mcpServers.compactMap { server in
        guard case .stdio(.bareCommand(let command), _, _) = server.transport else { return nil }
        return (server.name, command)
      })
  }
}
