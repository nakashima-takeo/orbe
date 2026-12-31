import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessExtensionCatalogResolverTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }
  private var orbe: URL { repo.appendingPathComponent(".orbe") }

  func testTrustedRepositoryPluginReplacesUserPluginWithoutMergingElements() throws {
    let userKit = Fixture.registeredFolder("kit", for: home)
    try Fixture.skill(in: userKit, "a", description: "ユーザー版")
    try Fixture.skill(in: userKit, "b")
    try Fixture.agent(in: userKit, "r", description: "d")
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a", description: "リポジトリ版")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    let runtime = catalog.runtime
    let replaced = runtime.resolveSkill(name: "kit:a").value
    XCTAssertEqual(replaced?.description, "リポジトリ版")
    XCTAssertEqual(replaced?.overridesUser, true)
    XCTAssertEqual(
      runtime.resolveSkill(name: "kit:b").reason,
      "スキル「kit:b」が見つかりません（ユーザー層の同名プラグインの定義は使いません）。", "ユーザー層の要素を補わない")
    XCTAssertNil(runtime.resolveAgentForStart(name: "kit:r").value)
    XCTAssertEqual(catalog.plugin("kit", .repository)?.overrideStatus, .overridesUser)
    XCTAssertEqual(catalog.plugin("kit", .repository)?.isActive, true)
    XCTAssertEqual(catalog.plugin("kit", .user)?.overrideStatus, .overriddenByRepository)
    XCTAssertEqual(catalog.plugin("kit", .user)?.isActive, false)
  }

  func testBrokenOrNonDirectoryRepositoryPluginDoesNotFallBackToUserPlugin() throws {
    let names = ["as-file", "as-link", "broken"]
    for name in names {
      try Fixture.skill(in: Fixture.registeredFolder(name, for: home), "s")
    }
    let plugins = orbe.appendingPathComponent("plugins")
    try Fixture.write("", to: plugins.appendingPathComponent("as-file"))
    try Fixture.symlink(
      plugins.appendingPathComponent("as-link"), to: Fixture.registeredFolder("as-link", for: home))
    try Fixture.write("{", to: plugins.appendingPathComponent("broken/plugin.json"))
    try Fixture.skill(in: plugins.appendingPathComponent("broken"), "s")
    try Fixture.write("説明", to: plugins.appendingPathComponent("README.md"))

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertEqual(catalog.runtime.skills, [])
    for name in names {
      XCTAssertEqual(catalog.plugin(name, .repository)?.plugin.validity, .invalid, name)
      XCTAssertEqual(catalog.plugin(name, .user)?.overrideStatus, .overriddenByRepository, name)
      XCTAssertEqual(catalog.plugin(name, .user)?.isActive, false, name)
      XCTAssertTrue(
        catalog.runtime.resolveSkill(name: "\(name):s").reason?.contains("切り替えません") == true, name)
    }
    XCTAssertEqual(
      catalog.plugin("as-file", .repository)?.plugin.diagnostics.map(\.code), [.notADirectory])
    XCTAssertEqual(
      catalog.plugin("as-link", .repository)?.plugin.diagnostics.map(\.code), [.symlinkRejected])
    XCTAssertNil(catalog.plugin("README.md", .repository), "プラグイン名でない通常ファイルは無視する")
  }

  func testRepositoryStandaloneDefinitionsOverrideUserOnlyWhenValid() throws {
    try Fixture.skill(in: home, "x", description: "ユーザー版")
    try Fixture.skill(in: home, "y", description: "ユーザー版")
    try Fixture.agent(in: home, "r", description: "ユーザー版")
    try Fixture.agent(in: home, "q", description: "ユーザー版")
    try Fixture.skill(in: orbe, "x", description: "リポジトリ版")
    try Fixture.write("---\nname: y\n---\n", to: orbe.appendingPathComponent("skills/y/SKILL.md"))
    try Fixture.agent(in: orbe, "r", description: "リポジトリ版")
    try Fixture.write(
      "---\nname: r\ndescription: [確認}\n---\n",
      to: orbe.appendingPathComponent("agents/a/r.md"))
    try Fixture.write(
      "---\nname: ''\ndescription: 確認\n---\n", to: orbe.appendingPathComponent("agents/b/r.md"))
    try Fixture.symlink(
      orbe.appendingPathComponent("agents/c/r.md"), to: home.appendingPathComponent("missing.md"))
    try Fixture.agent(in: orbe, "q", description: "")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.resolveSkill(name: "x").value?.description, "リポジトリ版")
    XCTAssertEqual(runtime.resolveSkill(name: "y").value?.description, "ユーザー版", "壊れたリポジトリ定義は上書きしない")
    XCTAssertEqual(runtime.resolveAgentForStart(name: "r").value?.description, "リポジトリ版")
    XCTAssertEqual(runtime.resolveAgentForStart(name: "q").value?.description, "ユーザー版")
    XCTAssertEqual(runtime.agents.map(\.name.rawValue), ["q", "r"])
    XCTAssertEqual(
      catalog.full.userStandalone.agents.filter(\.isActive).map(\.agent.name.rawValue), ["q"])
    let repositorySkills = statuses(catalog.full.repositoryStandalone?.skills ?? [])
    let userSkills = statuses(catalog.full.userStandalone.skills)
    XCTAssertEqual(repositorySkills["x"], "overridesUser/active")
    XCTAssertEqual(userSkills["x"], "overriddenByRepository/inactive")
    XCTAssertEqual(repositorySkills["y"], "none/inactive")
    XCTAssertEqual(userSkills["y"], "none/active")
  }

  func testDisabledPluginIsExcludedFromBothLayersButPreviewedForInspection() throws {
    try Fixture.skill(in: Fixture.registeredFolder("kit", for: home), "a")
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a")
    try Fixture.skill(in: Fixture.registeredFolder("other", for: home), "o")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true, disabled: ["kit"]))

    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["other:o"])
    XCTAssertTrue(catalog.runtime.resolveSkill(name: "kit:a").reason?.contains("無効化") == true)
    for source in [HarnessExtensionSource.repository, .user] {
      let entry = catalog.plugin("kit", source)
      XCTAssertEqual(entry?.isEnabled, false)
      XCTAssertEqual(entry?.isActive, false)
      XCTAssertEqual(entry?.plugin.package?.skills.map(\.name.rawValue), ["kit:a"], "設定確認用には中身を読む")
    }
    XCTAssertEqual(catalog.plugin("kit", .repository)?.overrideStatus, .overridesUser)
    XCTAssertEqual(catalog.plugin("kit", .user)?.overrideStatus, .overriddenByRepository)
  }

  func testUntrustedRepositoryIsOnlyPreviewed() throws {
    try writeSameDefinitionsInBothLayers()

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.skills.map(\.source), [.user, .user])
    XCTAssertEqual(runtime.resolveSkill(name: "kit:a").value?.description, "ユーザー版")
    XCTAssertNil(runtime.resolveSkill(name: "repo-only:z").value)
    XCTAssertEqual(catalog.plugin("kit", .repository)?.overrideStatus, .overrideCandidate)
    XCTAssertEqual(catalog.plugin("kit", .repository)?.isActive, false)
    XCTAssertEqual(catalog.plugin("kit", .user)?.overrideStatus, .protectedFromCandidate)
    XCTAssertEqual(catalog.plugin("kit", .user)?.isActive, true)
    assertStandaloneSkillIsOnlyPreviewed(catalog)
  }

  func testUnavailableConfigKeepsOnlyTheStandaloneUserDefinitions() throws {
    try writeSameDefinitionsInBothLayers()

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: .unavailable(reason: "設定 DB を開けません"))

    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["x"])
    XCTAssertNil(catalog.plugin("kit", .user), "何を登録したかが分からないので読まない")
    XCTAssertEqual(catalog.plugin("kit", .repository)?.isActive, false)
    XCTAssertTrue(catalog.full.userPluginsListIncomplete)
    XCTAssertEqual(
      catalog.full.layerDiagnostics.map(\.diagnostic.message),
      ["登録したプラグインを読み込めません（設定 DB を開けません）。"])
    XCTAssertTrue(
      catalog.runtime.resolveSkill(name: "kit:a").reason?.contains("読み込みが不完全") == true)
    assertStandaloneSkillIsOnlyPreviewed(catalog)
  }

  private func writeSameDefinitionsInBothLayers() throws {
    try Fixture.skill(in: Fixture.registeredFolder("kit", for: home), "a", description: "ユーザー版")
    try Fixture.skill(in: home, "x", description: "ユーザー版")
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a", description: "リポジトリ版")
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/repo-only"), "z")
    try Fixture.skill(in: orbe, "x", description: "リポジトリ版")
  }

  private func assertStandaloneSkillIsOnlyPreviewed(
    _ catalog: HarnessExtensionCatalog, line: UInt = #line
  ) {
    XCTAssertEqual(
      statuses(catalog.full.repositoryStandalone?.skills ?? [])["x"], "overrideCandidate/inactive",
      line: line)
    XCTAssertEqual(
      statuses(catalog.full.userStandalone.skills)["x"], "protectedFromCandidate/active",
      line: line)
  }

  func testResumeIsPinnedToTheLayerTheAgentStartedIn() throws {
    try Fixture.agent(in: home, "shared", description: "ユーザー版")
    try Fixture.agent(in: home, "user-only", description: "d")
    try Fixture.agent(in: orbe, "shared", description: "リポジトリ版")
    try Fixture.agent(in: orbe, "repo-only", description: "d")
    let identity = { (name: String, source: HarnessExtensionSource) in
      HarnessAgentIdentity(name: name, source: source)
    }

    let trusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true)
    ).runtime
    XCTAssertEqual(
      trusted.resolveAgentForResume(identity("shared", .repository)).value?.description, "リポジトリ版")
    XCTAssertNil(
      trusted.resolveAgentForResume(identity("shared", .user)).value, "上書きされたユーザー層のエージェントとして再開しない")
    XCTAssertNotNil(trusted.resolveAgentForResume(identity("user-only", .user)).value)

    let untrusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false)
    ).runtime
    XCTAssertTrue(
      untrusted.resolveAgentForResume(identity("repo-only", .repository)).reason?.contains(
        "信頼されていない")
        == true)
    XCTAssertNil(
      untrusted.resolveAgentForResume(identity("shared", .repository)).value,
      "ユーザー層の同名エージェントへ切り替えない")
    XCTAssertEqual(
      untrusted.resolveAgentForResume(identity("shared", .user)).value?.description, "ユーザー版")

    let unavailable = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: .unavailable(reason: "設定 DB を開けません")
    ).runtime
    XCTAssertTrue(
      unavailable.resolveAgentForResume(identity("shared", .repository)).reason?.contains(
        "設定を読み込めない")
        == true)
  }

  func testRejectionReasonPrefersBrokenDefinitionThenIncompleteLayerThenAbsence() throws {
    try Fixture.write("---\nname: x\n---\n", to: orbe.appendingPathComponent("skills/x/SKILL.md"))
    try Fixture.agent(in: orbe, "q", description: "")
    try Fixture.write("", to: home.appendingPathComponent("skills"))
    try Fixture.write("", to: orbe.appendingPathComponent("plugins"))

    let runtime = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true)
    ).runtime

    XCTAssertEqual(
      runtime.resolveSkill(name: "x").reason, "スキル「x」の定義が不正なため利用できません。",
      "ユーザー層のスキルの読込不完全より定義の破損を示す")
    XCTAssertEqual(
      runtime.resolveSkill(name: "ghost").reason, "スキル「ghost」はユーザー層の読み込みが不完全なため利用できません。")
    XCTAssertEqual(
      runtime.resolveAgentForStart(name: "q").reason, "エージェント「q」の定義が不正なため利用できません。")
    XCTAssertEqual(
      runtime.resolveAgentForStart(name: "ghost").reason, "エージェント「ghost」が見つかりません。",
      "スキルの読込不完全をエージェントの理由に混ぜない")
    XCTAssertEqual(
      runtime.resolveSkill(name: "kit:a").reason,
      "スキル「kit:a」はリポジトリ層のプラグイン一覧の読み込みが不完全なため利用できません。")
  }

  func testRejectionReasonPrefersNameCollisionOverBrokenDefinition() throws {
    let packages: KeyValuePairs<String, URL> = [
      "check": home, "team": orbe,
      "kit-check": Fixture.registeredFolder("kit", for: home),
      "tools-check": orbe.appendingPathComponent("plugins/tools"),
    ]
    for (name, root) in packages {
      try Fixture.agent(in: root, "a/\(name)")
      try Fixture.agent(in: root, "b/\(name)")
    }
    try Fixture.agent(in: Fixture.registeredFolder("tools", for: home), "tools-check")

    let runtime = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true)
    ).runtime

    for name in ["check", "team", "kit:kit-check"] {
      XCTAssertEqual(
        runtime.resolveAgentForStart(name: name).reason,
        "エージェント「\(name)」は同一コンテナ内で名前が衝突しているため利用できません。")
    }
    XCTAssertEqual(
      runtime.resolveAgentForStart(name: "tools:tools-check").reason,
      "リポジトリ層のプラグイン「tools」にあるエージェント「tools:tools-check」は名前が衝突しているため利用できません。",
      "ユーザー層の同名プラグインにある有効な定義へ切り替えない")
  }

  private func statuses(_ entries: [HarnessExtensionSkillEntry]) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: entries.map {
        ($0.skill.name.rawValue, "\($0.overrideStatus)/\($0.isActive ? "active" : "inactive")")
      })
  }
}
