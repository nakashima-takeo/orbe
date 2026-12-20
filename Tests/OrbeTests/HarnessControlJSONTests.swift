import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 読取 4 動詞の応答の組み立て（`HarnessControlJSON`）を、実際に読み込んだ統一カタログで固定する。設定 DB にだけ残る役割の
/// 優先順とプラグインの有効化の分類（`active` / `inactive` / `unknown` / `orphaned`）、`null`（継承）と `[]`（空の上書き）の
/// 区別、秘匿値と本文を出さないこと。
///
/// 壊れると何が起きるか: 一時的に壊れた `plugin.json` や未解決のリポジトリのせいで見えなかった使用中の設定が `orphaned` と出て、
/// 利用者が掃除のつもりで消す。`mcp.json` の環境変数の値や HTTP ヘッダーの値・`SKILL.md` の本文が socket の出力に載る。
final class HarnessControlJSONTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }
  private let workspace = UUID()

  private func candidate(_ model: String) -> HarnessFallbackCandidate {
    HarnessFallbackCandidate(kind: .claude, model: model)
  }

  private func inspection(
    _ catalog: HarnessExtensionCatalog, fallback: HarnessFallbackConfigState = .empty,
    plugins: HarnessPluginConfigState = .empty
  ) -> HarnessControlInspection {
    HarnessControlInspection(
      workspaceId: workspace, workspaceName: "main", targetPath: repo.path,
      userRoot: home.path,
      config: HarnessConfigSnapshot(
        isAvailable: true, unavailableReason: nil,
        extensions: HarnessExtensionConfigState(plugins: plugins), fallback: fallback),
      catalog: catalog)
  }

  private func roles(_ json: [String: Any]) -> [String: [String: Any]] {
    let list = json["roles"] as? [[String: Any]] ?? []
    return Dictionary(uniqueKeysWithValues: list.map { ($0["role"] as? String ?? "", $0) })
  }

  /// 実行中の役割は `active`、読めたが使われない役割は `inactive`、読込が欠けて不在を証明できない役割は `unknown`、
  /// 完全に読めたうえで見当たらない役割だけが `orphaned`。並びは生 UTF-8 昇順。
  func testPriorityListClassifiesStoredRolesByWhatTheCatalogCanProve() throws {
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try Fixture.roles(in: home, #"{"writer": {"description": "w"}}"#)
    try Fixture.roles(
      in: home.appendingPathComponent("plugins/kit"), #"{"review": {"description": "r"}}"#)
    try Fixture.write("{", to: home.appendingPathComponent("plugins/broken/plugin.json"))
    var fallback = HarnessFallbackConfigState()
    for name in ["writer", "kit:review", "gone", "lost:x", "broken:x"] {
      fallback.globalRoleChains[name] = [candidate("opus")]
    }
    fallback.workspaceRoleChains[workspace] = ["writer": []]

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false, disabled: ["kit"]))
    let json = HarnessControlJSON.priorityList(inspection(catalog, fallback: fallback))

    let list = json["roles"] as? [[String: Any]] ?? []
    XCTAssertEqual(
      list.map { $0["role"] as? String }, ["broken:x", "gone", "kit:review", "lost:x", "writer"])
    let byName = roles(json)
    XCTAssertEqual(byName["writer"]?["catalogStatus"] as? String, "active")
    XCTAssertEqual(byName["kit:review"]?["catalogStatus"] as? String, "inactive")
    XCTAssertEqual(byName["broken:x"]?["catalogStatus"] as? String, "unknown", "壊れたプラグイン")
    XCTAssertEqual(byName["gone"]?["catalogStatus"] as? String, "orphaned")
    XCTAssertEqual(byName["lost:x"]?["catalogStatus"] as? String, "orphaned")
    XCTAssertEqual(
      (byName["writer"]?["workspaceOverride"] as? [[String: Any]])?.isEmpty, true,
      "空の上書きは [] で出す")
    XCTAssertEqual(byName["writer"]?["source"] as? String, "unset", "空の上書きは全体の優先順へフォールバックする")
    XCTAssertTrue(byName["gone"]?["workspaceOverride"] is NSNull, "継承は null で出す")
    XCTAssertEqual(byName["gone"]?["roleSpecific"] as? Bool, true)

    let unresolved = HarnessExtensionCatalogLoader.loadForInspection(
      userRoot: home, unresolvedRepositoryPath: repo.appendingPathComponent("missing").path,
      policy: Fixture.policy(trusted: false, disabled: ["kit"]))
    let unprovable = roles(
      HarnessControlJSON.priorityList(inspection(unresolved, fallback: fallback)))
    XCTAssertEqual(
      unprovable["gone"]?["catalogStatus"] as? String, "unknown", "リポジトリ未解決では不在を証明できない")
    XCTAssertEqual(unprovable["writer"]?["catalogStatus"] as? String, "active")

    try Fixture.roles(in: home, "{")
    let brokenRoles = roles(
      HarnessControlJSON.priorityList(
        inspection(
          loadExtensionCatalog(
            userRoot: home, repository: repo,
            policy: Fixture.policy(trusted: false, disabled: ["kit"])),
          fallback: fallback)))
    XCTAssertEqual(
      brokenRoles["gone"]?["catalogStatus"] as? String, "unknown",
      "~/roles.json が読めなければ単発ロールの不在を証明できない")
    XCTAssertEqual(
      brokenRoles["lost:x"]?["catalogStatus"] as? String, "orphaned", "プラグインのロールは単発の欠けに左右されない")
  }

  /// 設定 DB に有効／無効が残るがカタログに無いプラグインは、全層の一覧が完全なときだけ `orphaned`。
  func testUnmatchedPluginOverridesAreOrphanedOnlyWhenEveryListIsComplete() throws {
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "a")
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

    try FileManager.default.removeItem(at: home.appendingPathComponent("plugins"))
    try Fixture.write("x", to: home.appendingPathComponent("plugins"))
    let broken = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false))
    XCTAssertTrue(broken.full.userPluginsListIncomplete, "前提: plugins が読めない")
    let unknown =
      HarnessControlJSON.pluginList(inspection(broken, plugins: plugins))["unmatchedOverrides"]
      as? [[String: Any]] ?? []
    XCTAssertEqual(
      unknown.map { $0["catalogStatus"] as? String }, ["unknown", "unknown", "unknown"])
  }

  /// 環境変数と HTTP ヘッダーは鍵名だけ、スキルの本文と役割の指示は出さない。応答はそのまま JSON にできる。
  func testStatusOmitsSecretValuesAndBodies() throws {
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try Fixture.skill(in: home, "notes", body: "SKILL-BODY-TEXT")
    try Fixture.roles(
      in: home, #"{"writer": {"description": "w", "instructions": "ROLE-INSTRUCTIONS"}}"#)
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
      "ENV-SECRET-VALUE", "HEADER-SECRET-VALUE", "SKILL-BODY-TEXT", "ROLE-INSTRUCTIONS",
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
    XCTAssertEqual(
      (user["roles"] as? [[String: Any]])?.first?["hasInstructions"] as? Bool, true)
    let repository = json["repository"] as? [String: Any]
    XCTAssertEqual(repository?["resolved"] as? Bool, true)
    XCTAssertEqual(repository?["trusted"] as? Bool, false)
    XCTAssertNil(repository?["trustedAt"], "信頼していなければキーごと省く")
  }
}
