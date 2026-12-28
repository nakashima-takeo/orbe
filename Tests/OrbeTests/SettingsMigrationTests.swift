import XCTest

@testable import Orbe

final class SettingsMigrationTests: OrbeTestCase {

  func testLegacySettingsMigrateWithoutLoss() throws {
    let legacy = """
      {"defaultAgent":"codex","agentPluginsInstalled":true,"completionInstalled":true,\
      "cachedShellPath":"/usr/local/bin:/usr/bin","fontSize":16,"theme":"dark",\
      "fontFamily":"Hack","backgroundOpacity":80,"backgroundBlur":true,\
      "cursorStyleBlink":false,"agentStateIcons":{"working":"gearshape"}}
      """
    try Data(legacy.utf8).write(to: settingsFile())

    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.fontSize], 16)
    XCTAssertEqual(layer[SettingKeys.backgroundOpacity], 80)
    XCTAssertEqual(layer[SettingKeys.backgroundBlur], true)
    XCTAssertEqual(layer[SettingKeys.cursorStyleBlink], false)
    XCTAssertEqual(layer[SettingKeys.theme], .dark)
    XCTAssertEqual(layer[SettingKeys.fontFamily], "Hack")
    XCTAssertEqual(layer[SettingKeys.defaultAgent], "codex")
    XCTAssertEqual(layer[SettingKeys.agentStateIcons], ["working": "gearshape"])

    let app = try XCTUnwrap(AppStatePersistence.load())
    XCTAssertEqual(app.agentPluginsInstalled, true)
    XCTAssertEqual(app.completionInstalled, true)
    XCTAssertEqual(app.cachedShellPath, "/usr/local/bin:/usr/bin")

    let raw = try String(contentsOf: settingsFile(), encoding: .utf8)
    XCTAssertTrue(raw.contains("\"version\" : 1"), "新形式 version マーカー")
    XCTAssertTrue(raw.contains("\"font-size\" : 16"), "canonical key（kebab）で書く")
    XCTAssertFalse(raw.contains("agentPluginsInstalled"), "アプリ状態は settings.json から消える")
    XCTAssertFalse(raw.contains("fontSize"), "camelCase は消える")
  }

  func testMigratedSettingsRoundTripInNewFormat() throws {
    let legacy = #"{"fontSize":13,"theme":"light","agentStateIcons":{"done":"checkmark.seal"}}"#
    try Data(legacy.utf8).write(to: settingsFile())
    let first = SettingsPersistence.loadGlobal()
    let second = SettingsPersistence.loadGlobal()
    XCTAssertEqual(first, second, "再 load は再移行せず同値")
    XCTAssertEqual(second[SettingKeys.fontSize], 13)
    XCTAssertEqual(second[SettingKeys.theme], .light)
    XCTAssertEqual(second[SettingKeys.agentStateIcons], ["done": "checkmark.seal"])
  }

  func testMigrationNormalizesValuesBeforeSavingVersionOne() throws {
    let legacy = #"""
      {"fontSize":100000,"backgroundOpacity":0,"fontFamily":"Menlo\nfont-size = 1",
       "defaultAgent":"unknown","backgroundBlur":false}
      """#
    try Data(legacy.utf8).write(to: settingsFile())
    let expected = SettingsLayer([
      .fontSize: .int(72), .backgroundOpacity: .int(20), .backgroundBlur: .bool(false),
    ])
    XCTAssertEqual(SettingsPersistence.loadGlobal(), expected)

    let file = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsFile()))
    let root = try XCTUnwrap(file as? [String: Any])
    XCTAssertEqual(root["version"] as? Int, 1)
    let values = try XCTUnwrap(root["values"] as? [String: Any])
    XCTAssertEqual(values["font-size"] as? Int, 72)
    XCTAssertEqual(values["background-opacity"] as? Int, 20)
    XCTAssertNil(values["font-family"])
    XCTAssertNil(values["default-agent"])
    XCTAssertEqual(SettingsPersistence.loadGlobal(), expected)
  }

  func testOutOfRangeThemeMigratesWithoutLosingOtherSettings() throws {
    try Data(#"{"defaultAgent":"claude","fontSize":16,"theme":"Dracula"}"#.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.theme], .auto, "値域外の theme は既定として載る")
    XCTAssertEqual(layer[SettingKeys.fontSize], 16, "他設定は失わない")
    XCTAssertEqual(layer[SettingKeys.defaultAgent], "claude")
  }

  func testLegacyFileWithRemovedKeyMigrates() throws {
    try Data(##"{"defaultAgent":"claude","cursorColor":"#89B4FA","fontSize":16}"##.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.defaultAgent], "claude")
    XCTAssertEqual(layer[SettingKeys.fontSize], 16)
  }

  func testMigrationMergesIntoExistingAppState() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    let legacy = """
      {"agentPluginsInstalled":true,"completionInstalled":true,\
      "cachedShellPath":"/usr/local/bin:/usr/bin","fontSize":16}
      """
    try Data(legacy.utf8).write(to: settingsFile())

    _ = SettingsPersistence.loadGlobal()

    let app = try XCTUnwrap(AppStatePersistence.load())
    XCTAssertEqual(app.preferredLanguage, "ja", "旧形式が持たない項目は移行で消えない")
    XCTAssertEqual(app.agentPluginsInstalled, true, "旧形式の項目は入る")
    XCTAssertEqual(app.completionInstalled, true, "旧形式の項目は入る")
    XCTAssertEqual(app.cachedShellPath, "/usr/local/bin:/usr/bin", "旧形式の項目は入る")
  }

  func testReMigrationDoesNotUndoInterveningAppStateWrites() throws {
    let legacy = #"{"agentPluginsInstalled":true,"fontSize":16}"#
    try Data(legacy.utf8).write(to: settingsFile())
    _ = SettingsPersistence.loadGlobal()

    AppStatePersistence.update {
      $0.preferredLanguage = "ja"
      $0.cachedShellPath = "/usr/local/bin:/usr/bin"
    }
    let before = try Data(contentsOf: appStateFile())

    try Data(legacy.utf8).write(to: settingsFile())
    _ = SettingsPersistence.loadGlobal()

    XCTAssertEqual(
      try Data(contentsOf: appStateFile()), before, "再移行は app-state を 1 バイトも変えない")
  }

  func testMissingSettingsFileYieldsEmptyLayer() {
    XCTAssertTrue(SettingsPersistence.loadGlobal().isEmpty, "欠落は空層（既定へ fallback）")
  }

  func testBrokenSettingsFileYieldsEmptyLayer() throws {
    try Data("{".utf8).write(to: settingsFile())
    XCTAssertTrue(SettingsPersistence.loadGlobal().isEmpty, "壊れは空層（既定へ fallback）")
  }

  func testV1FileWithOneTypeMismatchKeepsOtherSettingsAndDoesNotRewrite() throws {
    let raw = #"{"version":1,"values":{"font-size":"oops","theme":"dark","default-agent":"codex"}}"#
    try Data(raw.utf8).write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertNil(layer[SettingKeys.fontSize], "型不一致の font-size は落ちる")
    XCTAssertEqual(layer[SettingKeys.theme], .dark, "健全な他項目は生存する")
    XCTAssertEqual(layer[SettingKeys.defaultAgent], "codex")
    let after = try String(contentsOf: settingsFile(), encoding: .utf8)
    XCTAssertEqual(after, raw, "load では settings.json を書き換えない（原資産を保持）")
  }

  func testCorruptV1ValuesDoesNotWipeFile() throws {
    let raw = #"{"version":1,"values":123}"#
    try Data(raw.utf8).write(to: settingsFile())
    XCTAssertTrue(SettingsPersistence.loadGlobal().isEmpty, "構造破損 v1 は空層 fallback")
    let after = try String(contentsOf: settingsFile(), encoding: .utf8)
    XCTAssertEqual(after, raw, "破損 v1 でも load でファイルを書き換えない")
  }

  func testLegacyWorkspaceOverrideMigrates() throws {
    let legacy = """
      {"version":3,"activeWorkspace":0,"workspaces":[\
      {"name":"a","rootPath":"/","activeTab":0,\
      "tabs":[{"tree":{"leaf":{}}}],\
      "settingsOverride":{"fontSize":16,"backgroundOpacity":70,"backgroundBlur":true,\
      "theme":"dark","fontFamily":"Hack","cursorStyleBlink":false,\
      "agentStateIcons":{"working":"gearshape"}}}]}
      """
    try Data(legacy.utf8).write(to: workspacesFile())
    let file = try XCTUnwrap(WorkspacePersistence.load(), "旧 override 入りでも load 成功")
    let override = try XCTUnwrap(file.workspaces[0].settingsOverride, "上書き層へ変換される")
    XCTAssertEqual(override[SettingKeys.fontSize], 16)
    XCTAssertEqual(override[SettingKeys.backgroundOpacity], 70)
    XCTAssertEqual(override[SettingKeys.backgroundBlur], true)
    XCTAssertEqual(override[SettingKeys.theme], .dark)
    XCTAssertEqual(override[SettingKeys.fontFamily], "Hack")
    XCTAssertEqual(override[SettingKeys.cursorStyleBlink], false)
    XCTAssertEqual(override[SettingKeys.agentStateIcons], ["working": "gearshape"])
  }

  func testLegacyOverrideMixedWithNewFormatKeepsBothAndNewFormatWins() throws {
    let mixed = """
      {"version":3,"activeWorkspace":0,"workspaces":[\
      {"name":"a","rootPath":"/","activeTab":0,\
      "tabs":[{"tree":{"leaf":{}}}],\
      "settingsOverride":{"fontSize":16,"font-size":18,"fontFamily":"Hack","theme":"dark"}}]}
      """
    try Data(mixed.utf8).write(to: workspacesFile())
    let file = try XCTUnwrap(WorkspacePersistence.load(), "混在 override でも load 成功")
    let override = try XCTUnwrap(file.workspaces[0].settingsOverride, "上書き層へ変換される")
    XCTAssertEqual(override[SettingKeys.fontSize], 18, "両綴りにある項目は新形式の値が勝つ")
    XCTAssertEqual(override[SettingKeys.fontFamily], "Hack", "旧綴りにしか無い項目は旧から埋まる")
    XCTAssertEqual(override[SettingKeys.theme], .dark, "綴りが重なる theme も読める")
  }

}
