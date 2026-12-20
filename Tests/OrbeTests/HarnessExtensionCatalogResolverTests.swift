import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 2 層合成（同名プラグインの丸ごと置換と非フォールバック・単発の有効定義のみの上書き）・プラグイン無効の両層除外・
/// 未信頼リポジトリのプレビュー限定・再開時の所属層固定・使えない理由の優先順を守る。
final class HarnessExtensionCatalogResolverTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  private var home: URL { TestScratch.caseDir.appendingPathComponent("home") }
  private var repo: URL { TestScratch.caseDir.appendingPathComponent("repo") }
  private var orbe: URL { repo.appendingPathComponent(".orbe") }

  func testTrustedRepositoryPluginReplacesUserPluginWithoutMergingElements() throws {
    let userKit = home.appendingPathComponent("plugins/kit")
    try Fixture.skill(in: userKit, "a", description: "ユーザー版")
    try Fixture.skill(in: userKit, "b")
    try Fixture.roles(in: userKit, #"{"r": {"description": "d"}}"#)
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
    XCTAssertNil(runtime.resolveRoleForStart(name: "kit:r").value)
    XCTAssertEqual(catalog.plugin("kit", .repository)?.overrideStatus, .overridesUser)
    XCTAssertEqual(catalog.plugin("kit", .repository)?.isActive, true)
    XCTAssertEqual(catalog.plugin("kit", .user)?.overrideStatus, .overriddenByRepository)
    XCTAssertEqual(catalog.plugin("kit", .user)?.isActive, false)
  }

  func testBrokenOrNonDirectoryRepositoryPluginDoesNotFallBackToUserPlugin() throws {
    let names = ["as-file", "as-link", "broken"]
    for name in names {
      try Fixture.skill(in: home.appendingPathComponent("plugins/\(name)"), "s")
    }
    let plugins = orbe.appendingPathComponent("plugins")
    try Fixture.write("", to: plugins.appendingPathComponent("as-file"))
    try Fixture.symlink(
      plugins.appendingPathComponent("as-link"), to: home.appendingPathComponent("plugins/as-link"))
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
    try Fixture.roles(
      in: home, #"{"r": {"description": "ユーザー版"}, "q": {"description": "ユーザー版"}}"#)
    try Fixture.skill(in: orbe, "x", description: "リポジトリ版")
    try Fixture.write("---\nname: y\n---\n", to: orbe.appendingPathComponent("skills/y/SKILL.md"))
    try Fixture.roles(
      in: orbe, #"{"r": {"description": "リポジトリ版"}, "q": {"description": ""}}"#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.resolveSkill(name: "x").value?.description, "リポジトリ版")
    XCTAssertEqual(runtime.resolveSkill(name: "y").value?.description, "ユーザー版", "壊れたリポジトリ定義は上書きしない")
    XCTAssertEqual(runtime.resolveRoleForStart(name: "r").value?.description, "リポジトリ版")
    XCTAssertEqual(runtime.resolveRoleForStart(name: "q").value?.description, "ユーザー版")
    let repositorySkills = statuses(catalog.full.repositoryStandalone?.skills ?? [])
    let userSkills = statuses(catalog.full.userStandalone.skills)
    XCTAssertEqual(repositorySkills["x"], "overridesUser/active")
    XCTAssertEqual(userSkills["x"], "overriddenByRepository/inactive")
    XCTAssertEqual(repositorySkills["y"], "none/inactive")
    XCTAssertEqual(userSkills["y"], "none/active")
  }

  func testDisabledPluginIsExcludedFromBothLayersButPreviewedForInspection() throws {
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "a")
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a")
    try Fixture.skill(in: home.appendingPathComponent("plugins/other"), "o")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true, disabled: ["kit"]))

    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["other:o"])
    XCTAssertTrue(catalog.runtime.resolveSkill(name: "kit:a").reason?.contains("無効化") == true)
    for source in [HarnessRoleSource.repository, .user] {
      let entry = catalog.plugin("kit", source)
      XCTAssertEqual(entry?.isEnabled, false)
      XCTAssertEqual(entry?.isActive, false)
      XCTAssertEqual(entry?.plugin.package?.skills.map(\.name.rawValue), ["kit:a"], "設定確認用には中身を読む")
    }
    XCTAssertEqual(catalog.plugin("kit", .repository)?.overrideStatus, .overridesUser)
    XCTAssertEqual(catalog.plugin("kit", .user)?.overrideStatus, .overriddenByRepository)
  }

  func testUntrustedOrUnavailableRepositoryIsOnlyPreviewed() throws {
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "a", description: "ユーザー版")
    try Fixture.skill(in: home, "x", description: "ユーザー版")
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/kit"), "a", description: "リポジトリ版")
    try Fixture.skill(in: orbe.appendingPathComponent("plugins/repo-only"), "z")
    try Fixture.skill(in: orbe, "x", description: "リポジトリ版")

    for policy in [Fixture.policy(trusted: false), .unavailable(reason: "設定 DB を開けません")] {
      let catalog = loadExtensionCatalog(userRoot: home, repository: repo, policy: policy)

      let runtime = catalog.runtime
      XCTAssertEqual(runtime.skills.map(\.source), [.user, .user], "\(policy)")
      XCTAssertEqual(runtime.resolveSkill(name: "kit:a").value?.description, "ユーザー版")
      XCTAssertNil(runtime.resolveSkill(name: "repo-only:z").value)
      XCTAssertEqual(catalog.plugin("kit", .repository)?.overrideStatus, .overrideCandidate)
      XCTAssertEqual(catalog.plugin("kit", .repository)?.isActive, false)
      XCTAssertEqual(catalog.plugin("kit", .user)?.overrideStatus, .protectedFromCandidate)
      XCTAssertEqual(catalog.plugin("kit", .user)?.isActive, true)
      XCTAssertEqual(
        statuses(catalog.full.repositoryStandalone?.skills ?? [])["x"], "overrideCandidate/inactive"
      )
      XCTAssertEqual(
        statuses(catalog.full.userStandalone.skills)["x"], "protectedFromCandidate/active")
    }
  }

  func testResumeIsPinnedToTheLayerTheRoleStartedIn() throws {
    try Fixture.roles(
      in: home, #"{"shared": {"description": "ユーザー版"}, "user-only": {"description": "d"}}"#)
    try Fixture.roles(
      in: orbe, #"{"shared": {"description": "リポジトリ版"}, "repo-only": {"description": "d"}}"#)
    let identity = { (name: String, source: HarnessRoleSource) in
      HarnessRoleIdentity(name: name, source: source)
    }

    let trusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true)
    ).runtime
    XCTAssertEqual(
      trusted.resolveRoleForResume(identity("shared", .repository)).value?.description, "リポジトリ版")
    XCTAssertNil(
      trusted.resolveRoleForResume(identity("shared", .user)).value, "上書きされたユーザー層の役割として再開しない")
    XCTAssertNotNil(trusted.resolveRoleForResume(identity("user-only", .user)).value)

    let untrusted = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: false)
    ).runtime
    XCTAssertTrue(
      untrusted.resolveRoleForResume(identity("repo-only", .repository)).reason?.contains(
        "信頼されていない")
        == true)
    XCTAssertNil(
      untrusted.resolveRoleForResume(identity("shared", .repository)).value, "ユーザー層の同名役割へ切り替えない")
    XCTAssertEqual(
      untrusted.resolveRoleForResume(identity("shared", .user)).value?.description, "ユーザー版")

    let unavailable = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: .unavailable(reason: "設定 DB を開けません")
    ).runtime
    XCTAssertTrue(
      unavailable.resolveRoleForResume(identity("shared", .repository)).reason?.contains(
        "設定を読み込めない")
        == true)
  }

  /// 実行用ビューにない要素の理由は、定義の破損 → 読込不完全 → 不在の順に、要素の種類ごとに 1 つへ決める。
  func testRejectionReasonPrefersBrokenDefinitionThenIncompleteLayerThenAbsence() throws {
    try Fixture.write("---\nname: x\n---\n", to: orbe.appendingPathComponent("skills/x/SKILL.md"))
    try Fixture.roles(in: orbe, #"{"q": {"description": ""}}"#)
    try Fixture.write("", to: home.appendingPathComponent("skills"))
    try Fixture.write("", to: home.appendingPathComponent("plugins"))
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
      runtime.resolveRoleForStart(name: "q").reason, "役割「q」の定義が不正なため利用できません。")
    XCTAssertEqual(
      runtime.resolveRoleForStart(name: "ghost").reason, "役割「ghost」が見つかりません。",
      "スキルの読込不完全を役割の理由に混ぜない")
    XCTAssertEqual(
      runtime.resolveSkill(name: "kit:a").reason,
      "スキル「kit:a」はリポジトリ層とユーザー層のプラグイン一覧の読み込みが不完全なため利用できません。")
  }

  private func statuses(_ entries: [HarnessExtensionSkillEntry]) -> [String: String] {
    Dictionary(
      uniqueKeysWithValues: entries.map {
        ($0.skill.name.rawValue, "\($0.overrideStatus)/\($0.isActive ? "active" : "inactive")")
      })
  }
}
