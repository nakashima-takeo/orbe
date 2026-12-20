import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 外部 MCP サーバーの合成（単発の 2 層上書き・プラグインの置換と無効化・異供給源の同名衝突除外）と、接続時の
/// `PATH` 解決を守る。
///
/// 壊れると何が起きるか: 未信頼リポジトリや無効化したプラグインのサーバーが起動する、同名サーバーのどちらかが
/// 黙って選ばれる、衝突が読込診断に紛れて設定画面の表示が二重になる、`PATH` に無いコマンドを送って
/// CLI がセッションごと起動を拒否する。
final class HarnessExtensionCatalogMCPResolverTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }
  private var orbe: URL { repo.appendingPathComponent(".orbe") }

  func testTrustedRepositoryStandaloneOverridesUserAndBrokenDefinitionKeepsUser() throws {
    try mcp(home, #"{"mcpServers": {"a": {"command": "user-a"}, "b": {"command": "user-b"}}}"#)
    try mcp(
      orbe, #"{"mcpServers": {"a": {"command": "repo-a"}, "b": {"command": "x", "cwd": "/"}}}"#)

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

  /// 異なる供給源の同名サーバーは双方を除外し、衝突は `mcpCollisions` の 1 箇所だけに載せる。無効化プラグインと
  /// 置換されたユーザー層プラグインは衝突の母集合へ入れない。
  func testCrossSourceCollisionExcludesBothAndIgnoresInactiveSources() throws {
    try mcp(home, #"{"mcpServers": {"shared": {"command": "s"}, "solo": {"command": "s"}}}"#)
    try mcp(
      home.appendingPathComponent("plugins/alpha"),
      #"{"mcpServers": {"shared": {"command": "a"}, "own": {"command": "a"}}}"#)
    try mcp(
      home.appendingPathComponent("plugins/off"), #"{"mcpServers": {"solo": {"command": "o"}}}"#)
    try mcp(
      home.appendingPathComponent("plugins/kit"), #"{"mcpServers": {"own": {"command": "user"}}}"#)
    try mcp(orbe.appendingPathComponent("plugins/kit"), #"{"mcpServers": {}}"#)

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
    XCTAssertEqual(catalog.plugin("alpha", .user)?.mcpServers.map(\.isConflicted), [false, true])
    XCTAssertEqual(catalog.plugin("off", .user)?.mcpServers.map(\.isActive), [false])
    XCTAssertEqual(
      catalog.plugin("kit", .user)?.mcpServers.map(\.overrideStatus), [.overriddenByRepository])
  }

  func testBareCommandsResolveAgainstGivenSearchPathAndUnresolvedAreExcluded() throws {
    let bin = TestScratch.caseDir.appendingPathComponent("bin")
    try HarnessExtensionCatalogMCPTests.executable(at: bin.appendingPathComponent("mytool"))
    try mcp(
      home,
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

    let resolved = runtime.resolveMCPServers(searchPATH: "/nonexistent:\(bin.path)")
    XCTAssertEqual(
      resolved.servers,
      [
        HarnessACPMCPServer(
          name: "found", command: bin.appendingPathComponent("mytool").path, args: ["x"],
          env: [.init(name: "K", value: "v")]),
        .http(name: "web", url: "https://example.com/mcp"),
      ])
    XCTAssertEqual(resolved.excluded, [.init(name: "gone", reason: .commandNotFound)])
    XCTAssertEqual(
      runtime.resolveMCPServers(searchPATH: nil).excluded.map(\.name), ["found", "gone"],
      "PATH の無い環境では裸コマンドを送らない")
  }

  private func mcp(_ packageRoot: URL, _ json: String) throws {
    try HarnessExtensionCatalogMCPTests.mcp(in: packageRoot, json)
  }

  private func commands(_ runtime: HarnessExtensionRuntimeView) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: runtime.mcpServers.compactMap { server in
        guard case .stdio(.bareCommand(let command), _, _) = server.transport else { return nil }
        return (server.name, command)
      })
  }
}
