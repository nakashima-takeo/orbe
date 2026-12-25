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
}
