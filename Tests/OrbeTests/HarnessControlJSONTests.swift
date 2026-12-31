import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessControlJSONTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }
  private let workspace = UUID()

  private func inspection(
    _ catalog: HarnessExtensionCatalog, plugins: HarnessPluginConfigState = .empty,
    registered: [HarnessRegisteredPlugin] = [],
    checks: [String: HarnessPluginCoordinator.Check] = [:]
  ) -> HarnessControlInspection {
    HarnessControlInspection(
      workspaceId: workspace, workspaceName: "main", targetPath: repo.path,
      userRoot: home.path,
      config: HarnessConfigSnapshot(
        isAvailable: true, unavailableReason: nil,
        extensions: HarnessExtensionConfigState(
          plugins: plugins, registeredPlugins: registered)),
      catalog: catalog, pluginChecks: checks)
  }

  func testUnmatchedPluginOverridesAreOrphanedOnlyWhenEveryListIsComplete() throws {
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try Fixture.skill(in: Fixture.registeredFolder("kit", for: home), "a")
    let plugins = HarnessPluginConfigState(
      globalDisabled: ["kit", "ghost"], workspaceOverrides: [workspace: ["phantom": true]])

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false, disabled: ["kit"]))
    let json = HarnessControlJSON.pluginList(inspection(catalog, plugins: plugins))

    let listed = json["plugins"] as? [[String: Any]] ?? []
    XCTAssertEqual(listed.map { $0["name"] as? String }, ["kit"])
    XCTAssertEqual(listed.first?["enabled"] as? Bool, false)
    XCTAssertTrue(listed.first?["workspaceOverride"] is NSNull)
    let unmatched = json["unmatchedOverrides"] as? [[String: Any]] ?? []
    XCTAssertEqual(unmatched.map { $0["name"] as? String }, ["ghost", "phantom"])
    XCTAssertEqual(unmatched.map { $0["catalogStatus"] as? String }, ["orphaned", "orphaned"])
    XCTAssertEqual(unmatched.last?["workspaceOverride"] as? Bool, true)

    let repositoryPlugins = repo.appendingPathComponent(".orbe/plugins")
    try Fixture.write("x", to: repositoryPlugins)
    let repositoryBroken = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false, disabled: ["kit"]))
    XCTAssertFalse(repositoryBroken.full.userPluginsListIncomplete, "前提: ユーザー層は読める")
    XCTAssertTrue(
      repositoryBroken.full.repositoryPluginsListIncomplete, "前提: 未信頼リポジトリの plugins が読めない")
    let repositoryUnknown =
      HarnessControlJSON.pluginList(inspection(repositoryBroken, plugins: plugins))[
        "unmatchedOverrides"] as? [[String: Any]] ?? []
    XCTAssertEqual(
      repositoryUnknown.map { $0["catalogStatus"] as? String }, ["unknown", "unknown"])
    try FileManager.default.removeItem(at: repositoryPlugins)

    let broken = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: .unavailable(reason: "設定 DB を開けません"))
    XCTAssertTrue(broken.full.userPluginsListIncomplete, "前提: 登録の一覧を読めない")
    let unknown =
      HarnessControlJSON.pluginList(inspection(broken, plugins: plugins))["unmatchedOverrides"]
      as? [[String: Any]] ?? []
    XCTAssertEqual(
      unknown.map { $0["catalogStatus"] as? String }, ["unknown", "unknown", "unknown"])
  }

  func testRegisteredPluginsReportTheirSourceAndTheLastCheck() throws {
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    for id in ["kit", "local"] {
      try Fixture.skill(in: Fixture.registeredFolder(id, for: home), "a")
    }
    let (registeredAt, updatedAt) = (
      Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 60)
    )
    let commit = String(repeating: "a", count: 40)
    let gitHub = HarnessRegisteredPlugin.GitHub(
      remote: try XCTUnwrap(HarnessPluginRemote(url: "https://git.example.com/acme/market.git")),
      ref: .name("refs/heads/main"), subpath: "plugins", marketplacePlugin: "Kit",
      commit: commit, autoUpdate: true)
    let inspected = inspection(
      loadExtensionCatalog(
        userRoot: home, repository: repo, policy: Fixture.policy(trusted: false)),
      registered: [
        HarnessRegisteredPlugin(
          id: "kit", source: .gitHub(gitHub), registeredAt: registeredAt, updatedAt: updatedAt),
        HarnessRegisteredPlugin(
          id: "local", source: .local(path: "/kits/local"), registeredAt: registeredAt,
          updatedAt: registeredAt),
      ], checks: ["kit": .init(at: updatedAt, result: .failure(.noPlugin))])

    let expected: [NSDictionary] = [
      [
        "kind": "github", "repository": "git.example.com/acme/market",
        "url": "https://git.example.com/acme/market.git",
        "ref": "refs/heads/main", "subpath": "plugins", "marketplacePlugin": "Kit",
        "commit": commit, "autoUpdate": true, "registeredAt": "1970-01-01T00:00:00.000Z",
        "updatedAt": "1970-01-01T00:01:00.000Z",
        "lastCheck": [
          "at": "1970-01-01T00:01:00.000Z", "error": HarnessPluginError.noPlugin.message(.en),
        ],
      ],
      ["kind": "local", "path": "/kits/local", "registeredAt": "1970-01-01T00:00:00.000Z"],
    ]
    for json in [HarnessControlJSON.status(inspected), HarnessControlJSON.pluginList(inspected)] {
      let plugins = try XCTUnwrap(json["plugins"] as? [[String: Any]])
      XCTAssertEqual(plugins.map { $0["registration"] as? NSDictionary }, expected)
    }
  }

  func testAgentListKeepsCollidingPathsAndTheEffectiveUserDefinition() throws {
    let orbe = repo.appendingPathComponent(".orbe")
    try Fixture.agent(in: home, "personal/check")
    try Fixture.agent(in: orbe, "b/check")
    try Fixture.write("---\ndescription: 共有\n---\n", to: orbe.appendingPathComponent("shared.md"))
    for folder in ["a", "c"] {
      let parent = orbe.appendingPathComponent("agents/\(folder)")
      try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        atPath: parent.appendingPathComponent("check.md").path,
        withDestinationPath: "../../shared.md")
    }
    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    let list = HarnessControlJSON.agentList(inspection(catalog))
    let agents = try XCTUnwrap(list["agents"] as? [[String: Any]])
    XCTAssertEqual(
      agents.map { $0["relativePath"] as? String },
      ["agents/b/check.md", "agents/a/check.md", "agents/personal/check.md"],
      "同じファイルを指すリンクは 1 件にまとめる")
    XCTAssertEqual(agents.map { $0["active"] as? Bool }, [false, false, true])
    XCTAssertEqual(agents.map { $0["validity"] as? String }, ["invalid", "invalid", "valid"])
  }

  func testStatusOmitsSecretValuesAndBodies() throws {
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try Fixture.skill(in: home, "notes", body: "SKILL-BODY-TEXT")
    try Fixture.agent(in: home, "writer", description: "w", body: "AGENT-INSTRUCTIONS")
    try Fixture.mcp(
      in: home,
      #"""
      {"mcpServers": {
        "local": {"command": "node", "env": {"API_TOKEN": "ENV-SECRET-VALUE"}},
        "remote": {"type": "http", "url": "https://example.com/mcp",
                   "headers": {"Authorization": "HEADER-SECRET-VALUE"}}
      }}
      """#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false))
    let json = HarnessControlJSON.status(inspection(catalog))

    XCTAssertTrue(JSONSerialization.isValidJSONObject(json))
    let text = try XCTUnwrap(
      String(bytes: try JSONSerialization.data(withJSONObject: json), encoding: .utf8))
    for secret in [
      "ENV-SECRET-VALUE", "HEADER-SECRET-VALUE", "SKILL-BODY-TEXT", "AGENT-INSTRUCTIONS",
    ] {
      XCTAssertFalse(text.contains(secret), secret)
    }
    let user = (json["standalone"] as? [String: Any])?["user"] as? [String: Any] ?? [:]
    let servers = Dictionary(
      uniqueKeysWithValues: (user["mcpServers"] as? [[String: Any]] ?? []).map {
        ($0["name"] as? String ?? "", $0["transport"] as? [String: Any] ?? [:])
      })
    XCTAssertEqual(servers["local"]?["envKeys"] as? [String], ["API_TOKEN"])
    XCTAssertEqual(servers["remote"]?["headerNames"] as? [String], ["Authorization"])
    let agent = try XCTUnwrap((user["agents"] as? [[String: Any]])?.first)
    XCTAssertEqual(agent["hasInstructions"] as? Bool, true)
    XCTAssertEqual(agent["relativePath"] as? String, "agents/writer.md")
    XCTAssertEqual(
      agent["filePath"] as? String,
      Fixture.canonicalPath(home.appendingPathComponent("agents/writer.md")))
    let repository = json["repository"] as? [String: Any]
    XCTAssertEqual(repository?["resolved"] as? Bool, true)
    XCTAssertEqual(repository?["trusted"] as? Bool, false)
    XCTAssertNil(repository?["trustedAt"], "信頼していなければキーごと省く")
  }
}
