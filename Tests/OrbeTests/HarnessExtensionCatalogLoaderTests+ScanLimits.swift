import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  private var maxCandidates: Int { HarnessFileConfinement.Limits.maxLayerCandidates }

  func testReadsOnlyFirst512PluginsInRawNameOrder() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let names = (0...maxCandidates).map { String(format: "p%03d", $0) }
    func addPlugin(_ name: String) throws {
      try FileManager.default.createDirectory(
        at: repo.appendingPathComponent(".orbe/plugins/\(name)"),
        withIntermediateDirectories: true)
    }
    for name in names.dropFirst() + [".git"] { try addPlugin(name) }
    let atLimit = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))
    XCTAssertFalse(atLimit.runtime.repositoryRuntimeIncomplete, "512 件ちょうどは打ち切らず、ドットで始まるフォルダは数えない")

    try addPlugin(names[0])
    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertEqual(catalog.full.plugins.map(\.plugin.name), Array(names.dropLast()))
    XCTAssertTrue(catalog.runtime.repositoryRuntimeIncomplete)
    XCTAssertEqual(
      catalog.full.layerDiagnostics.map { "\($0.section):\($0.diagnostic.code)" },
      ["plugins:entryLimitExceeded"])
  }

  func testOversizedFolderDoesNotHideTheSkillsListedAfterIt() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let assets = home.appendingPathComponent("skills/assets")
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    for index in 0...HarnessFileConfinement.Limits.maxLayerRawEntries {
      createEmptyFile(assets.appendingPathComponent("e\(index)"))
    }
    try Fixture.skill(in: home, "review")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["review"])
    let standalone = catalog.full.userStandalone
    XCTAssertTrue(standalone.skillsIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  func testContainerScanStopsAfter4096RawEntriesIncludingDotEntries() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let plugins = repo.appendingPathComponent(".orbe/plugins")
    try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
    let maxRawEntries = HarnessFileConfinement.Limits.maxLayerRawEntries
    for index in 0..<maxRawEntries {
      createEmptyFile(plugins.appendingPathComponent(".e\(index)"))
    }
    let atLimit = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))
    XCTAssertFalse(atLimit.runtime.repositoryRuntimeIncomplete, "4,096 件ちょうどは打ち切らない")

    createEmptyFile(plugins.appendingPathComponent(".e\(maxRawEntries)"))
    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertTrue(catalog.runtime.repositoryRuntimeIncomplete)
    XCTAssertEqual(
      catalog.full.layerDiagnostics.map { "\($0.section):\($0.diagnostic.code)" },
      ["plugins:entryLimitExceeded"])
  }

  func testUserLayerScanIgnoresDotEntriesAndUnregisteredPluginsAndExposesBrokenLinks() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    try Fixture.skill(in: home, "ok")
    try Fixture.skill(in: home, ".hidden")
    try Fixture.skill(in: home.appendingPathComponent("plugins/kit"), "s")
    try Fixture.symlink(
      home.appendingPathComponent("skills/broken"),
      to: TestScratch.caseDir.appendingPathComponent("nowhere"))

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    XCTAssertEqual(standalone.skills.map(\.skill.name.rawValue), ["ok"])
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.brokenSymlink])
    XCTAssertTrue(standalone.skillsIncomplete)
    XCTAssertEqual(catalog.full.plugins, [])
    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["ok"])
  }

  func testReadsOnlyFirst512AgentsInPathOrder() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let names = (0..<maxCandidates).map { String(format: "r%03d", $0) }
    for name in names { try Fixture.agent(in: home, "z/\(name)") }
    let atLimit = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    XCTAssertFalse(atLimit.full.userStandalone.agentsIncomplete, "512 件ちょうどは打ち切らない")

    // z.md は z/ 配下のどのファイルよりも相対パス順で先になる。
    try Fixture.agent(in: home, "z")
    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    XCTAssertEqual(standalone.agents.map(\.agent.name.rawValue), Array(names.dropLast()) + ["z"])
    XCTAssertTrue(standalone.agentsIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  func testRepositoryAgentAtDepth64RemainsAvailableWhenDeeperFilesAreSkipped() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    let path = String(repeating: "d/", count: 62)
    try Fixture.agent(in: orbe, path + "inside")
    try Fixture.agent(in: orbe, path + "d/outside")

    let catalog = loadExtensionCatalog(
      userRoot: TestScratch.caseDir.appendingPathComponent("home"), repository: repo,
      policy: Fixture.policy(trusted: true))

    XCTAssertEqual(catalog.runtime.agents.map(\.name.rawValue), ["inside"])
    XCTAssertEqual(catalog.full.repositoryStandalone?.agentsIncomplete, true)
    XCTAssertEqual(
      catalog.full.repositoryStandalone?.diagnostics.map(\.diagnostic.code), [.symlinkLoop])
  }

  func testAgentsScanDiagnosticsStopAtTheLimitWithoutLosingIncompleteness() throws {
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    let limit = HarnessFileConfinement.Limits.maxEntryDiagnostics
    func load(links: Range<Int>) throws -> HarnessExtensionStandaloneView {
      for index in links {
        try Fixture.symlink(orbe.appendingPathComponent("agents/link\(index)"), to: repo)
      }
      let catalog = loadExtensionCatalog(
        userRoot: TestScratch.caseDir.appendingPathComponent("home"), repository: repo,
        policy: Fixture.policy(trusted: true))
      return try XCTUnwrap(catalog.full.repositoryStandalone)
    }

    let atLimit = try load(links: 0..<limit)
    XCTAssertEqual(
      atLimit.diagnostics.map(\.diagnostic.code), Array(repeating: .symlinkEscape, count: limit),
      "上限ちょうどは省略しない")

    let exceeded = try load(links: limit..<limit + 2)
    XCTAssertEqual(
      exceeded.diagnostics.map(\.diagnostic.code),
      Array(repeating: .symlinkEscape, count: limit - 1) + [.diagnosticLimitExceeded])
    XCTAssertEqual(
      exceeded.diagnostics.last?.path,
      Fixture.canonicalPath(orbe.appendingPathComponent("agents")))
    XCTAssertTrue(exceeded.agentsIncomplete)
  }

  func testCollisionDiagnosticListsFirstEightPathsAndCountsTheRest() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let nested = (0..<9).map { "d\($0)/check" }
    func collisionMessages() -> Set<String> {
      let catalog = loadExtensionCatalog(
        userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
      return Set(
        catalog.full.userStandalone.agents.flatMap(\.agent.diagnostics).map(\.message))
    }
    let listed = nested.prefix(8).map { "agents/\($0).md" }.joined(separator: "、")

    for path in nested.prefix(8) { try Fixture.agent(in: home, path) }
    XCTAssertEqual(
      collisionMessages(), ["エージェント名「check」が同一コンテナ内で衝突しています（\(listed)）。"],
      "8 件ちょうどは省略しない")

    // agents/ 直下の z.md は、読込順では先頭、相対パス順では末尾になる。
    try Fixture.agent(in: home, nested[8])
    try Fixture.write(
      "---\nname: check\ndescription: 確認\n---\n",
      to: home.appendingPathComponent("agents/z.md"))
    XCTAssertEqual(
      collisionMessages(), ["エージェント名「check」が同一コンテナ内で衝突しています（\(listed)、ほか 2 件）。"],
      "読込順ではなく、相対パスの昇順で先頭の 8 件を示す")
  }

  private func createEmptyFile(_ url: URL) {
    let fd = open(url.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
    XCTAssertGreaterThanOrEqual(fd, 0, url.path)
    close(fd)
  }
}
