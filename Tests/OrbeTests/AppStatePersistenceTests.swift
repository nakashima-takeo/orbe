import XCTest

@testable import Orbe

final class AppStatePersistenceTests: OrbeTestCase {

  func testUpdateChangesOnlyTheMutatedField() {
    AppStatePersistence.save(
      AppStateFile(
        agentPluginsInstalled: true, completionInstalled: true, cachedShellPath: "/bin/zsh",
        preferredLanguage: nil))
    AppStatePersistence.update { $0.preferredLanguage = "ja" }
    let loaded = AppStatePersistence.load()
    XCTAssertEqual(loaded?.preferredLanguage, "ja")
    XCTAssertEqual(loaded?.agentPluginsInstalled, true, "他 field は保持")
    XCTAssertEqual(loaded?.completionInstalled, true, "他 field は保持")
    XCTAssertEqual(loaded?.cachedShellPath, "/bin/zsh", "他 field は保持")
  }

  func testDecodesLegacyJsonWithoutPreferredLanguage() throws {
    let legacy = #"{"completionInstalled":true}"#
    try legacy.data(using: .utf8)!.write(to: appStateFile())
    let loaded = AppStatePersistence.load()
    XCTAssertEqual(loaded?.completionInstalled, true)
    XCTAssertNil(loaded?.preferredLanguage, "欠落キーは nil（デコード失敗にしない）")
  }

  func testMissingFileLoadsNil() {
    XCTAssertNil(AppStatePersistence.load(), "ファイル不在は nil（呼び出し側が既定 fallback）")
  }

  func testLegacySingleDigestDecodesWithoutLossAndMigratesToPerCLIDigests() throws {
    let legacy = """
      {"agentPluginsInstalled":true,"registeredAgentPluginDigest":"legacy-digest",\
      "cachedShellPath":"/opt/bin:/usr/bin","preferredLanguage":"ja"}
      """
    try Data(legacy.utf8).write(to: appStateFile())

    let loaded = try XCTUnwrap(AppStatePersistence.load())
    XCTAssertEqual(loaded.agentPluginsInstalled, true)
    XCTAssertEqual(loaded.cachedShellPath, "/opt/bin:/usr/bin")
    XCTAssertEqual(loaded.preferredLanguage, "ja")
    XCTAssertNil(loaded.registeredAgentPluginDigests, "旧単一指紋は CLI 別記録へ引き継がない")

    AppStatePersistence.update { $0.registeredAgentPluginDigests = ["claude": "digest-1"] }

    let migrated = try XCTUnwrap(AppStatePersistence.load())
    XCTAssertEqual(migrated.registeredAgentPluginDigests, ["claude": "digest-1"])
    XCTAssertEqual(migrated.agentPluginsInstalled, true)
    XCTAssertEqual(migrated.cachedShellPath, "/opt/bin:/usr/bin")
    XCTAssertEqual(migrated.preferredLanguage, "ja")
    let raw = try String(contentsOf: appStateFile(), encoding: .utf8)
    XCTAssertFalse(raw.contains("\"registeredAgentPluginDigest\""), "再保存で旧単一キーは消える")
  }
}
