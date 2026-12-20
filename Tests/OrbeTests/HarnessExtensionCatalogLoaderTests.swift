import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 拡張カタログの 4 経路（ユーザー/リポジトリ × 単発/プラグイン）の統一読込、`plugin.json`・`roles.json` の破損隔離、
/// 不在時の非作成を守る。
final class HarnessExtensionCatalogLoaderTests: OrbeTestCase {
  typealias Fixture = ExtensionCatalogFixture

  func testAbsentFoldersYieldEmptyCatalogWithoutCreatingDirectories() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home-missing")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertEqual(catalog.runtime.skills, [])
    XCTAssertEqual(catalog.runtime.roles, [])
    XCTAssertEqual(catalog.full.plugins, [])
    XCTAssertEqual(catalog.full.layerDiagnostics, [])
    XCTAssertFalse(catalog.full.userRuntimeIncomplete || catalog.full.repositoryRuntimeIncomplete)
    XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: repo.appendingPathComponent(".orbe").path))
  }

  func testFourPathsLoadIntoUnifiedPackages() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let repo = TestScratch.caseDir.appendingPathComponent("repo")
    let orbe = repo.appendingPathComponent(".orbe")
    try Fixture.skill(in: home, "u-skill")
    try Fixture.roles(in: home, #"{"u-role": {"description": "ユーザー役割"}}"#)
    let kit = home.appendingPathComponent("plugins/kit")
    try Fixture.skill(in: kit, "k-skill")
    try Fixture.roles(in: kit, #"{"k-role": {"description": "プラグイン役割"}}"#)
    try Fixture.skill(in: orbe, "r-skill")
    let tools = orbe.appendingPathComponent("plugins/tools")
    try Fixture.write(
      #"{"name": "tools", "version": "1.0.0"}"#, to: tools.appendingPathComponent("plugin.json"))
    try Fixture.skill(in: tools, "t-skill")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: repo, policy: Fixture.policy(trusted: true))

    XCTAssertEqual(
      catalog.runtime.skills.map { "\($0.name.rawValue)@\($0.source)" },
      ["kit:k-skill@user", "r-skill@repository", "tools:t-skill@repository", "u-skill@user"])
    XCTAssertEqual(catalog.runtime.roles.map(\.name.rawValue), ["kit:k-role", "u-role"])
    XCTAssertNil(catalog.plugin("kit", .user)?.plugin.manifest, "plugin.json 省略時はディレクトリ名で認識する")
    XCTAssertEqual(catalog.plugin("kit", .user)?.isActive, true)
    XCTAssertEqual(catalog.plugin("tools", .repository)?.plugin.manifest?.version, "1.0.0")
    XCTAssertEqual(
      catalog.plugin("tools", .repository)?.plugin.resolvedRootPath, Fixture.canonicalPath(tools))
    XCTAssertEqual(
      catalog.runtime.resolveSkill(name: "r-skill").value?.directoryPath,
      Fixture.canonicalPath(orbe.appendingPathComponent("skills/r-skill")))
  }

  func testBrokenPluginManifestExcludesWholePluginWithoutReadingContents() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let kit = home.appendingPathComponent("plugins/kit")
    try Fixture.write(#"{"name": "other"}"#, to: kit.appendingPathComponent("plugin.json"))
    try Fixture.skill(in: kit, "k-skill")
    try Fixture.roles(in: kit, #"{"k-role": {"description": "d"}}"#)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let entry = catalog.plugin("kit", .user)
    XCTAssertEqual(entry?.plugin.validity, .invalid)
    XCTAssertEqual(entry?.isActive, false)
    XCTAssertNil(entry?.plugin.package, "配下の roles.json・skills/ を読まない")
    XCTAssertEqual(
      entry?.plugin.diagnostics.map(\.code), [.pluginNameMismatch(expected: "kit", actual: "other")]
    )
    XCTAssertEqual(
      catalog.runtime.resolveSkill(name: "kit:k-skill").reason,
      "プラグイン「kit」が不正または読み込み上限で打ち切られたため、スキル「kit:k-skill」は利用できません。")
    XCTAssertNotNil(catalog.runtime.resolveRoleForStart(name: "kit:k-role").reason)
  }

  func testRolesManifestExcludesOnlyInvalidRolesAndNormalizesInstructions() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    let instructionsFile = home.appendingPathComponent("prompts/from-file.md")
    try Fixture.write(
      Data([0xEF, 0xBB, 0xBF]) + Data("\r\n  ファイル指示\r\n".utf8), to: instructionsFile)
    try Fixture.roles(
      in: home,
      """
      {
        "inline": {"description": "インライン", "instructions": "  \\n指示\\r\\n  "},
        "blank": {"description": "空指示", "instructions": " \\n "},
        "from-file": {"description": "ファイル", "instructionsFile": "prompts/from-file.md"},
        "unknown": {"description": "d", "allowed-skills": []},
        "both": {"description": "d", "instructions": null, "instructionsFile": "absent.md"},
        "absolute": {"description": "d", "instructionsFile": "/etc/absent.md"},
        "not-md": {"description": "d", "instructionsFile": "prompts/from-file.txt"},
        "missing": {"description": "d", "instructionsFile": "absent.md"},
        "Upper": {"description": "d"}
      }
      """)

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    let runtime = catalog.runtime
    XCTAssertEqual(runtime.roles.map(\.name.rawValue), ["blank", "from-file", "inline"])
    XCTAssertEqual(runtime.resolveRoleForStart(name: "inline").value?.instructions, "指示")
    XCTAssertNil(runtime.resolveRoleForStart(name: "blank").value?.instructions, "空の指示は指示なし")
    XCTAssertEqual(
      runtime.resolveRoleForStart(name: "from-file").value?.instructions, "ファイル指示", "BOM を除去する")
    let roles = Dictionary(
      uniqueKeysWithValues: catalog.full.userStandalone.roles.map {
        ($0.role.name.rawValue, $0.role)
      })
    XCTAssertEqual(
      roles["from-file"]?.instructionsFilePath, Fixture.canonicalPath(instructionsFile))
    XCTAssertEqual(roles["unknown"]?.diagnostics.map(\.code), [.unknownKey("allowed-skills")])
    XCTAssertEqual(
      roles["both"]?.diagnostics.map(\.code), [.conflictingRoleInstructions], "ファイルを読む前に排他違反で止める")
    XCTAssertEqual(roles["absolute"]?.diagnostics.map(\.code), [.invalidInstructionsFile])
    XCTAssertEqual(roles["not-md"]?.diagnostics.map(\.code), [.invalidInstructionsFile])
    XCTAssertEqual(roles["missing"]?.diagnostics.map(\.code), [.missingInstructionsFile])
    XCTAssertEqual(roles["Upper"]?.diagnostics.map(\.code), [.invalidRoleName("Upper")])
    XCTAssertFalse(catalog.full.userStandalone.rolesIncomplete, "個々の役割の不正はセクションを不完全にしない")
  }

  func testBrokenRolesManifestLeavesSkillsOfSamePackage() throws {
    let home = TestScratch.caseDir.appendingPathComponent("home")
    try Fixture.roles(in: home, "{")
    try Fixture.skill(in: home, "s")

    let catalog = loadExtensionCatalog(
      userRoot: home, repository: nil, policy: Fixture.policy(trusted: false))

    XCTAssertNotNil(catalog.runtime.resolveSkill(name: "s").value)
    XCTAssertTrue(catalog.full.userStandalone.rolesIncomplete)
    XCTAssertFalse(catalog.full.userStandalone.skillsIncomplete)
    XCTAssertTrue(catalog.runtime.userRuntimeIncomplete)
    XCTAssertEqual(
      catalog.full.userStandalone.diagnostics.map {
        "\($0.section.rawValue):\($0.diagnostic.code)"
      },
      ["roles:invalidJSON"])
  }
}
