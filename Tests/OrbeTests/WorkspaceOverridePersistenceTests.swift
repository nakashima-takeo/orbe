import XCTest

@testable import Orbe

final class WorkspaceOverridePersistenceTests: OrbeTestCase {

  private func writeOverrideJSON(
    _ override: String, version: Int = WorkspacePersistence.version,
    tab: String = #"{"kind":"terminal","cwd":"/"}"#
  ) throws {
    let file = """
      {"version":\(version),"activeWorkspace":0,"workspaces":[\
      {"name":"a","rootPath":"/","activeTab":0,"tabs":[\(tab)],\
      "settingsOverride":\(override)}]}
      """
    try Data(file.utf8).write(to: workspacesFile())
  }

  func testOverrideWithTypeMismatchOrUnknownKeyKeepsOtherKeys() throws {
    try writeOverrideJSON(
      #"{"font-size":"oops","future-setting":1,"theme":"dark","default-agent":"codex"}"#)
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    let override = try XCTUnwrap(loaded.workspaces[0].settingsOverride, "層ごと消えず上書きは残る")
    XCTAssertNil(override[SettingKeys.fontSize], "型不一致の font-size だけが落ちる")
    XCTAssertEqual(override[SettingKeys.theme], .dark, "健全な他項目は生存する")
    XCTAssertEqual(override[SettingKeys.defaultAgent], "codex", "健全な他項目は生存する")
  }

  func testWorkspaceAgentLaunchCommandOverrideDropsOnlyInvalidKeyAndCollapsesEmptyLayer() throws {
    try writeOverrideJSON(
      #"{"agent-command-claude":"  ENV=1 claude  ","agent-command-codex":"codex 'unclosed"}"#)
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    let override = try XCTUnwrap(loaded.workspaces[0].settingsOverride)
    XCTAssertEqual(override[SettingKeys.agentCommandClaude], "ENV=1 claude")
    XCTAssertNil(override[SettingKeys.agentCommandCodex], "未閉じ引用符の 1 キーだけ落ちる")

    try writeOverrideJSON(#"{"agent-command-claude":"   "}"#)
    let collapsed = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertNil(
      collapsed.workspaces[0].settingsOverride, "不正キーだけで層が空になったら nil（継承）へ畳む")
  }

  func testAppWideSettingsInOverrideAreDroppedKeepingOtherKeys() throws {
    let override = """
      {"font-size":18,"harness-fallback-threshold":85,"harness-fallback-overage":"after-plan"}
      """
    var expected = SettingsLayer()
    expected[SettingKeys.fontSize] = 18

    try writeOverrideJSON(override)
    XCTAssertEqual(
      try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].settingsOverride, expected)

    try writeOverrideJSON(override, version: 3, tab: #"{"tree":{"leaf":{"cwd":"/"}}}"#)
    XCTAssertEqual(
      try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].settingsOverride, expected,
      "旧形式のファイルでも同じ")
  }
}
