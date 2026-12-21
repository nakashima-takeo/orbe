import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 2 層シンボリックリンク境界（リポジトリ層の閉じ込め・ユーザー層の dotfiles 追従と論理ルート外 `..` の拒否）と、
/// 両層で `/private` を外した実体パスの保持を守る。
extension HarnessExtensionCatalogLoaderTests {
  func testRepositoryLayerRejectsSymlinkedSkillsAndFilesEscapingBoundary() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    let outside = TestScratch.caseDir.appendingPathComponent("outside")
    try Fixture.skill(in: outside, "linked")
    try Fixture.write("外部", to: outside.appendingPathComponent("secret.md"))
    try Fixture.write("外部", to: repo.appendingPathComponent("outside.md"))
    try Fixture.write("内部", to: orbe.appendingPathComponent("prompts/inner.md"))
    try Fixture.symlink(
      orbe.appendingPathComponent("skills/linked"),
      to: outside.appendingPathComponent("skills/linked"))
    try Fixture.symlink(
      orbe.appendingPathComponent("absolute-link.md"),
      to: outside.appendingPathComponent("secret.md"))
    try FileManager.default.createSymbolicLink(
      atPath: orbe.appendingPathComponent("relative-link.md").path,
      withDestinationPath: "prompts/inner.md")
    try Fixture.roles(
      in: orbe,
      """
      {
        "parent": {"description": "d", "instructionsFile": "../outside.md"},
        "absolute-link": {"description": "d", "instructionsFile": "absolute-link.md"},
        "relative-link": {"description": "d", "instructionsFile": "relative-link.md"}
      }
      """)

    let catalog = loadExtensionCatalog(
      userRoot: TestScratch.caseDir.appendingPathComponent("home"), repository: repo,
      policy: Fixture.policy(trusted: true))

    let skills = catalog.full.repositoryStandalone?.skills ?? []
    XCTAssertEqual(skills.map(\.skill.name.rawValue), ["linked"])
    XCTAssertEqual(skills.first?.skill.diagnostics.map(\.code), [.symlinkRejected])
    XCTAssertNotNil(catalog.runtime.resolveSkill(name: "linked").reason)
    let roles = Dictionary(
      uniqueKeysWithValues: (catalog.full.repositoryStandalone?.roles ?? []).map {
        ($0.role.name.rawValue, $0.role)
      })
    XCTAssertEqual(roles["parent"]?.validity, .invalid, "`..` で .orbe の外へ出られない")
    XCTAssertEqual(roles["absolute-link"]?.validity, .invalid, "境界外を指すリンクを辿らない")
    XCTAssertEqual(
      catalog.runtime.resolveRoleForStart(name: "relative-link").value?.instructions, "内部",
      "境界内を指すリンクは辿る")
    XCTAssertEqual(catalog.runtime.roles.map(\.name.rawValue), ["relative-link"])
  }

  func testUserLayerFollowsDotfilesSymlinksAndRejectsOnlyLogicalRootEscape() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let dotfiles = TestScratch.caseDir.appendingPathComponent("dotfiles")
    let kit = dotfiles.appendingPathComponent("kit")
    try Fixture.skill(in: kit, "k-skill")
    try Fixture.write("論理上の親", to: kit.appendingPathComponent("r.md"))
    try Fixture.write("物理上の親", to: dotfiles.appendingPathComponent("elsewhere/r.md"))
    try FileManager.default.createDirectory(
      at: dotfiles.appendingPathComponent("elsewhere/deep"), withIntermediateDirectories: true)
    try Fixture.symlink(
      kit.appendingPathComponent("shared"), to: dotfiles.appendingPathComponent("elsewhere/deep"))
    try Fixture.write("外部", to: dotfiles.appendingPathComponent("outside.md"))
    try Fixture.roles(
      in: kit,
      """
      {
        "r": {"description": "d", "instructionsFile": "shared/../r.md"},
        "escape": {"description": "d", "instructionsFile": "../outside.md"}
      }
      """)
    try Fixture.symlink(home.appendingPathComponent("plugins/kit"), to: kit)
    try Fixture.skill(in: dotfiles, "solo")
    try Fixture.symlink(
      home.appendingPathComponent("skills/solo"), to: dotfiles.appendingPathComponent("skills/solo")
    )

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.skills.map(\.name.rawValue), ["kit:k-skill", "solo"])
    XCTAssertEqual(
      runtime.resolveRoleForStart(name: "kit:r").value?.instructions, "論理上の親",
      "`..` はシンボリックリンクの実体ではなく辿ってきた経路の親へ戻る")
    let escape = catalog.plugin("kit", .user)?.plugin.package?.roles.first {
      $0.name.localName == "escape"
    }
    XCTAssertEqual(escape?.diagnostics.map(\.code), [.symlinkEscape])
    let paths = [
      catalog.plugin("kit", .user)?.plugin.resolvedRootPath,
      runtime.resolveSkill(name: "kit:k-skill").value?.directoryPath,
      runtime.resolveSkill(name: "solo").value?.directoryPath,
      catalog.plugin("kit", .user)?.plugin.package?.roles.first { $0.name.localName == "r" }?
        .instructionsFilePath,
    ]
    XCTAssertEqual(
      paths,
      [
        Fixture.canonicalPath(kit),
        Fixture.canonicalPath(kit.appendingPathComponent("skills/k-skill")),
        Fixture.canonicalPath(dotfiles.appendingPathComponent("skills/solo")),
        Fixture.canonicalPath(kit.appendingPathComponent("r.md")),
      ])
    XCTAssertFalse(paths.contains { $0?.hasPrefix("/private/") == true })
  }

  func testUserLayerStripsPrivatePrefixWhenRootIsAbsentOrUnopenable() throws {
    let caseDir = Fixture.canonicalPath(TestScratch.caseDir)
    let privateCaseDir = URL(fileURLWithPath: "/private" + caseDir, isDirectory: true)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: privateCaseDir.path), "前提: 作業ディレクトリが /private 配下")
    try Fixture.symlink(
      TestScratch.caseDir.appendingPathComponent("broken-home"),
      to: TestScratch.caseDir.appendingPathComponent("nowhere"))
    try Fixture.write("通常ファイル", to: TestScratch.caseDir.appendingPathComponent("file-home"))

    for name in ["missing-home", "broken-home", "file-home"] {
      let catalog = loadExtensionCatalog(
        userRoot: privateCaseDir.appendingPathComponent(name), repository: nil,
        policy: Fixture.policy(trusted: false))

      let expected = caseDir + "/" + name
      XCTAssertEqual(catalog.full.userStandalone.resolvedRootPath, expected, name)
      let rootDiagnostics = catalog.full.layerDiagnostics.filter { $0.section == .root }
      XCTAssertEqual(rootDiagnostics.map(\.path), name == "missing-home" ? [] : [expected], name)
    }
  }
}
