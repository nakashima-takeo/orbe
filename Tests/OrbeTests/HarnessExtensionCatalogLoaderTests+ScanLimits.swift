import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コンテナ直下の有界走査（候補 512 件・生エントリ 4,096 件・ドットファイル無視・壊れたリンクの露出）と
/// `roles.json` の役割数上限（512 件）を守る。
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

  func testRolesManifestReadsOnlyFirst512RolesInNameOrder() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let names = (0...maxCandidates).map { String(format: "r%03d", $0) }
    let manifest = { (names: ArraySlice<String>) in
      "{" + names.map { #""\#($0)": {"description": "d"}"# }.joined(separator: ",") + "}"
    }
    try Fixture.roles(in: home, manifest(names.dropLast()))
    let atLimit = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))
    XCTAssertFalse(atLimit.full.userStandalone.rolesIncomplete, "512 件ちょうどは打ち切らない")

    try Fixture.roles(in: home, manifest(names[...]))
    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let standalone = catalog.full.userStandalone
    XCTAssertEqual(standalone.roles.map(\.role.name.rawValue), Array(names.dropLast()))
    XCTAssertTrue(standalone.rolesIncomplete)
    XCTAssertEqual(standalone.diagnostics.map(\.diagnostic.code), [.entryLimitExceeded])
  }

  private func createEmptyFile(_ url: URL) {
    let fd = open(url.path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
    XCTAssertGreaterThanOrEqual(fd, 0, url.path)
    close(fd)
  }
}
