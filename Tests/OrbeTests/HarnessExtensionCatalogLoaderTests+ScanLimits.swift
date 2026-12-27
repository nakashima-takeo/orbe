import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessExtensionCatalogLoaderTests {
  private var maxCandidates: Int { HarnessFileConfinement.Limits.maxLayerCandidates }

  func testContainerScanKeepsFirst512CandidatesInRawNameOrder() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let names = (0...maxCandidates).map { String(format: "s%03d", $0) }
    for name in names.dropLast() {
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent("skills/\(name)"), withIntermediateDirectories: true)
    }
    let atLimit = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    XCTAssertFalse(atLimit.full.userStandalone.skillsIncomplete, "512 件ちょうどは打ち切らない")

    try FileManager.default.createDirectory(
      at: home.appendingPathComponent("skills/\(names[maxCandidates])"),
      withIntermediateDirectories: true)
    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    XCTAssertEqual(standalone.skills.map(\.skill.name.rawValue), Array(names.dropLast()))
    XCTAssertTrue(standalone.skillsIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  func testContainerScanStopsAfter4096RawEntriesIncludingDotEntries() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let plugins = home.appendingPathComponent("plugins")
    try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
    let maxRawEntries = HarnessFileConfinement.Limits.maxLayerRawEntries
    for index in 0..<maxRawEntries {
      createEmptyFile(plugins.appendingPathComponent(".e\(index)"))
    }
    let atLimit = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    XCTAssertFalse(atLimit.runtime.userRuntimeIncomplete, "4,096 件ちょうどは打ち切らない")

    createEmptyFile(plugins.appendingPathComponent(".e\(maxRawEntries)"))
    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertTrue(catalog.runtime.userRuntimeIncomplete)
    XCTAssertEqual(
      catalog.full.layerDiagnostics.map { "\($0.section):\($0.diagnostic.code)" },
      ["plugins:entryLimitExceeded"])
  }

  func testUserLayerScanIgnoresDotEntriesAndExposesBrokenLinks() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    try Fixture.skill(in: home, "ok")
    try Fixture.skill(in: home, ".hidden")
    try Fixture.skill(in: home.appendingPathComponent("plugins/.git"), "s")
    try Fixture.symlink(
      home.appendingPathComponent("skills/broken"),
      to: TestScratch.caseDir.appendingPathComponent("nowhere"))

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let skills = catalog.full.userStandalone.skills.map(\.skill)
    XCTAssertEqual(skills.map(\.name.rawValue), ["broken", "ok"])
    XCTAssertEqual(skills.first?.diagnostics.map(\.code), [.brokenSymlink])
    XCTAssertEqual(catalog.full.plugins, [])
    XCTAssertEqual(catalog.runtime.skills.map(\.name.rawValue), ["ok"])
    XCTAssertFalse(catalog.runtime.userRuntimeIncomplete)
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

  private func createEmptyFile(_ url: URL) {
    let fd = open(url.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
    XCTAssertGreaterThanOrEqual(fd, 0, url.path)
    close(fd)
  }
}
