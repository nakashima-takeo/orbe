import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  func testRepositoryLayerRejectsSymlinkedSkillsAndFilesEscapingBoundary() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    let outside = TestScratch.caseDir.appendingPathComponent("outside")
    try Fixture.skill(in: outside, "linked")
    let externalAgent = "---\ndescription: 外部\n---\n外部の指示"
    try Fixture.write(externalAgent, to: outside.appendingPathComponent("secret.md"))
    try Fixture.write(externalAgent, to: repo.appendingPathComponent("outside.md"))
    try Fixture.write(
      "---\ndescription: d\n---\n内部", to: orbe.appendingPathComponent("prompts/inner.md"))
    try Fixture.symlink(
      orbe.appendingPathComponent("skills/linked"),
      to: outside.appendingPathComponent("skills/linked"))
    try Fixture.symlink(orbe.appendingPathComponent("agents/sub/shared"), to: outside)
    try Fixture.symlink(
      orbe.appendingPathComponent("agents/absolute-link.md"),
      to: outside.appendingPathComponent("secret.md"))
    try FileManager.default.createSymbolicLink(
      atPath: orbe.appendingPathComponent("agents/relative-link.md").path,
      withDestinationPath: "../prompts/inner.md")
    try FileManager.default.createSymbolicLink(
      atPath: orbe.appendingPathComponent("agents/parent.md").path,
      withDestinationPath: "../../outside.md")

    let catalog = loadExtensionCatalog(
      userRoot: TestScratch.caseDir.appendingPathComponent("home"), repository: repo,
      policy: Fixture.policy(trusted: true))

    XCTAssertEqual(catalog.full.repositoryStandalone?.skills, [])
    XCTAssertEqual(
      catalog.full.repositoryStandalone?.diagnostics.filter { $0.section == .skills }
        .map(\.diagnostic.code), [.symlinkEscape])
    XCTAssertNotNil(catalog.runtime.resolveSkill(name: "linked").reason)
    let agents = Dictionary(
      uniqueKeysWithValues: (catalog.full.repositoryStandalone?.agents ?? []).map {
        ($0.agent.name.rawValue, $0.agent)
      })
    XCTAssertEqual(agents["parent"]?.diagnostics.map(\.code), [.symlinkEscape])
    XCTAssertEqual(agents["absolute-link"]?.diagnostics.map(\.code), [.symlinkEscape])
    XCTAssertEqual(
      catalog.full.repositoryStandalone?.diagnostics.filter { $0.section == .agents }
        .map(\.diagnostic.code), [.symlinkEscape])
    XCTAssertEqual(
      catalog.runtime.resolveAgentForStart(name: "relative-link").value?.instructions, "内部",
      "境界内を指すリンクは辿る")
    XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["relative-link"])
  }

  func testUserLayerFollowsDotfilesOnceAndReportsCyclesAndBrokenLinks() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let dotfiles = TestScratch.caseDir.appendingPathComponent("dotfiles")
    let kit = dotfiles.appendingPathComponent("kit")
    try Fixture.skill(in: kit, "k-skill")
    try Fixture.agent(in: dotfiles, "r", body: "共有指示")
    try Fixture.symlink(
      home.appendingPathComponent("agents/shared"),
      to: dotfiles.appendingPathComponent("agents"))
    try Fixture.symlink(
      dotfiles.appendingPathComponent("agents/back"), to: home.appendingPathComponent("agents"))
    try Fixture.symlink(
      home.appendingPathComponent("agents/broken.md"),
      to: dotfiles.appendingPathComponent("missing.md"))
    try Fixture.symlink(Fixture.registeredFolder("kit", for: home), to: kit)
    try Fixture.skill(in: dotfiles, "solo")
    try Fixture.symlink(
      home.appendingPathComponent("skills/solo"), to: dotfiles.appendingPathComponent("skills/solo")
    )
    try Fixture.skill(in: home, "own")
    for (link, target) in [
      "skills/alias": "own", "skills/copy/SKILL.md": "../own/SKILL.md",
      "agents/named.md": "shared/lead.md", "agents/group/lead.md": "../shared/lead.md",
    ] {
      try Fixture.symlink(home.appendingPathComponent(link), toPath: target)
    }
    try Fixture.agent(in: dotfiles, "lead", body: "同じ指示")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.skills.map(\.name.rawValue), ["kit:k-skill", "own", "solo"])
    XCTAssertEqual(runtime.agents.map(\.name.rawValue), ["lead", "named", "r"])
    XCTAssertEqual(runtime.resolveAgentForStart(name: "r").value?.instructions, "共有指示")
    let standalone = catalog.full.userStandalone
    let agents = standalone.agents.map(\.agent)
    XCTAssertTrue(standalone.agentsIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.symlinkLoop])
    XCTAssertEqual(
      standalone.skills.map(\.skill.relativePath), ["skills/own/SKILL.md", "skills/solo/SKILL.md"])
    XCTAssertEqual(
      agents.map(\.relativePath),
      ["agents/broken.md", "agents/group/lead.md", "agents/named.md", "agents/shared/r.md"])
    XCTAssertEqual(agents.first?.diagnostics.map(\.code), [.brokenSymlink])
    let paths = [
      catalog.plugin("kit", .user)?.plugin.resolvedRootPath,
      runtime.resolveSkill(name: "kit:k-skill").value?.directoryPath,
      runtime.resolveSkill(name: "solo").value?.directoryPath,
      agents.last?.filePath,
    ]
    XCTAssertEqual(
      paths,
      [
        Fixture.canonicalPath(kit),
        Fixture.canonicalPath(kit.appendingPathComponent("skills/k-skill")),
        Fixture.canonicalPath(dotfiles.appendingPathComponent("skills/solo")),
        Fixture.canonicalPath(dotfiles.appendingPathComponent("agents/r.md")),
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
