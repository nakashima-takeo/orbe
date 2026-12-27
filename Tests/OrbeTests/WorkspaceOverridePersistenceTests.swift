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

  func testInvalidEnumerationsPreserveOtherSettingsAndBothOriginalFiles() throws {
    let values = """
      {"theme":"unknown","emoji-font":"unknown","notification-sound":"unknown",
       "default-agent":"unknown","harness-approval-policy":"unknown",
       "harness-fallback-overage":"unknown","job-default-approval-policy":"unknown",
       "job-default-interaction-policy":"unknown","future-setting":1,"font-size":18,
       "background-blur":false,"agent-state-icons":{"future-state":"future.symbol"}}
      """
    let rawGlobal = Data(#"{"version":1,"values":\#(values)}"#.utf8)
    try rawGlobal.write(to: settingsFile())
    try writeOverrideJSON(values)
    let rawWorkspaces = try Data(contentsOf: workspacesFile())
    let expected = SettingsLayer([
      .fontSize: .int(18), .backgroundBlur: .bool(false),
      .agentStateIcons: .stringMap(["future-state": "future.symbol"]),
    ])
    XCTAssertEqual(SettingsPersistence.loadGlobal(), expected)
    let file = try XCTUnwrap(WorkspacePersistence.load())
    let override = try XCTUnwrap(file.workspaces[0].settingsOverride)
    XCTAssertEqual(override, expected)
    XCTAssertEqual(try Data(contentsOf: settingsFile()), rawGlobal)
    XCTAssertEqual(try Data(contentsOf: workspacesFile()), rawWorkspaces)

    let choices: [SettingID: String] = [
      .theme: "dark", .emojiFont: "apple", .notificationSound: "custom", .defaultAgent: "agy",
      .harnessApprovalPolicy: "ask", .harnessFallbackOverage: "after-plan",
      .jobDefaultApprovalPolicy: "never", .jobDefaultInteractionPolicy: "fail",
    ]
    SettingsPersistence.saveGlobal(SettingsLayer(choices.mapValues(SettingValue.string)))
    let global = SettingsPersistence.loadGlobal()
    let effective = EffectiveSettings(global.overlaid(with: override))
    for (id, choice) in choices {
      XCTAssertEqual(effective.value(id), .string(choice), "\(id)")
      let row = WindowController.configRow(
        descriptor: SettingsRegistry.descriptor(id), global: global, override: override,
        availableAgents: ["harness"])
      XCTAssertEqual(row["scope"] as? String, "global", "\(id)")
      XCTAssertEqual(row["value"] as? String, choice, "\(id)")
    }
  }

  func testInvalidCustomSoundsInheritGlobalSourcesAndCollapseEmptyOverride() throws {
    let sounds = #"""
      {"notification-sound-custom-done":{"file":".","duration":"1"},
       "notification-sound-custom-waiting":{"file":"wait.wav","duration":"0.0001"}}
      """#
    try writeOverrideJSON(sounds)
    let file = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertNil(file.workspaces[0].settingsOverride)

    let done = CustomSoundSource(file: "a.wav", name: "a.mp3", duration: 1)
    let waiting = CustomSoundSource(file: "b.wav", name: "b.mp3", duration: 2)
    var global = SettingsLayer()
    global[SettingKeys.notificationSoundCustomDone] = done
    global[SettingKeys.notificationSoundCustomWaiting] = waiting
    let mixed = #"""
      {"notification-sound-custom-done":{"file":"d.wav","name":"  ","duration":"1"},
       "notification-sound-custom-waiting":{"file":"w.wav","duration":"10.001"},"font-size":16}
      """#
    try writeOverrideJSON(mixed)
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    let override = try XCTUnwrap(loaded.workspaces[0].settingsOverride)
    XCTAssertEqual(override, SettingsLayer([.fontSize: .int(16)]))
    let effective = EffectiveSettings(global.overlaid(with: override))
    XCTAssertEqual(effective[SettingKeys.notificationSoundCustomDone], done)
    XCTAssertEqual(effective[SettingKeys.notificationSoundCustomWaiting], waiting)
  }

  func testLegacyOverrideNormalizesRangesAndFontWhilePreservingThemeFallback() throws {
    let raw = #"""
      {"fontSize":0,"backgroundOpacity":101,"fontFamily":"  ","theme":"unknown","backgroundBlur":true}
      """#
    try writeOverrideJSON(raw, version: 3, tab: #"{"tree":{"leaf":{"cwd":"/"}}}"#)
    let loaded = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(
      loaded.workspaces[0].settingsOverride,
      SettingsLayer([
        .fontSize: .int(6), .backgroundOpacity: .int(100), .theme: .string("auto"),
        .backgroundBlur: .bool(true),
      ]))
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
