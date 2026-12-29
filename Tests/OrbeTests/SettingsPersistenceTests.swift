import XCTest

@testable import Orbe

final class SettingsPersistenceTests: OrbeTestCase {

  func testLayerRoundTrip() {
    var layer = SettingsLayer()
    layer[SettingKeys.fontSize] = 16
    layer[SettingKeys.theme] = .dark
    layer[SettingKeys.fontFamily] = "Menlo"
    layer[SettingKeys.backgroundOpacity] = 80
    layer[SettingKeys.backgroundBlur] = true
    layer[SettingKeys.cursorStyleBlink] = false
    layer[SettingKeys.defaultAgent] = "codex"
    layer[SettingKeys.agentStateIcons] = ["working": "gearshape"]
    layer[SettingKeys.notificationSound] = .custom
    layer[SettingKeys.notificationSoundCustomDone] = CustomSoundSource(
      file: "a1b2.wav", name: "chime.mp3", duration: 1.834)
    layer[SettingKeys.notificationSoundCustomWaitingSameAsDone] = false
    SettingsPersistence.saveGlobal(layer)
    XCTAssertEqual(SettingsPersistence.loadGlobal(), layer)
  }

  func testCustomSoundSourceDiskRepresentation() throws {
    var layer = SettingsLayer()
    layer[SettingKeys.notificationSoundCustomDone] = CustomSoundSource(
      file: "a1b2.wav", name: "chime.mp3", duration: 1.834)
    SettingsPersistence.saveGlobal(layer)
    let raw = try String(contentsOf: settingsFile(), encoding: .utf8)
    XCTAssertTrue(raw.contains("\"notification-sound-custom-done\""))
    XCTAssertTrue(raw.contains("\"file\" : \"a1b2.wav\""))
    XCTAssertTrue(raw.contains("\"duration\" : \"1.834\""), "秒はミリ秒まで（往復しても丸め直されない）")
  }

  func testMalformedCustomSoundSourceReadsAsUnset() throws {
    for bad in [
      #"{"name":"x","duration":"1.0"}"#,
      #"{"file":"a.wav","duration":"nope"}"#,
      #"{"file":"a.wav","duration":"0"}"#,
      #"{"file":"../evil.wav","duration":"1.0"}"#,
    ] {
      try Data(#"{"version":1,"values":{"notification-sound-custom-done":\#(bad)}}"#.utf8)
        .write(to: settingsFile())
      XCTAssertNil(
        SettingsPersistence.loadGlobal()[SettingKeys.notificationSoundCustomDone], bad)
    }
  }

  func testCustomSoundSourceWithoutNameFallsBackToTheFileName() throws {
    try Data(
      #"{"version":1,"values":{"notification-sound-custom-done":{"file":"a.wav","duration":"2.5"}}}"#
        .utf8
    ).write(to: settingsFile())
    let source = SettingsPersistence.loadGlobal()[SettingKeys.notificationSoundCustomDone]
    XCTAssertEqual(source, CustomSoundSource(file: "a.wav", name: "a.wav", duration: 2.5))
  }

  func testUnknownNotificationSoundReadsAsUnset() throws {
    try Data(#"{"version":1,"values":{"notification-sound":"no-such-sound"}}"#.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertNil(layer[SettingKeys.notificationSound])
    XCTAssertEqual(EffectiveSettings(layer)[SettingKeys.notificationSound], .default)
  }

  func testDiskRepresentationUsesCanonicalKeys() throws {
    var layer = SettingsLayer()
    layer[SettingKeys.fontSize] = 16
    layer[SettingKeys.theme] = .dark
    SettingsPersistence.saveGlobal(layer)
    let raw = try String(contentsOf: settingsFile(), encoding: .utf8)
    XCTAssertTrue(raw.contains("\"version\" : 1"))
    XCTAssertTrue(raw.contains("\"font-size\" : 16"))
    XCTAssertTrue(raw.contains("\"theme\" : \"dark\""), "theme は小文字 rawValue")
  }

  func testUnknownKeysIgnored() throws {
    try Data(#"{"version":1,"values":{"font-size":14,"no-such-key":"x"}}"#.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.fontSize], 14, "既知 key は読める")
  }

  func testOutOfRangeIntClampedOnLoad() throws {
    try Data(
      #"{"version":1,"values":{"font-size":500,"background-opacity":0,"notification-sound-volume":0}}"#
        .utf8
    ).write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.fontSize], 72, "上限超えは上限へ")
    XCTAssertEqual(layer[SettingKeys.backgroundOpacity], 20, "下限未満は下限へ")
    XCTAssertEqual(
      layer[SettingKeys.notificationSoundVolume], 5,
      "手書きの音量 0 も下限へ——ここが丸めるので、鳴らす判断は音量を見なくてよい")
  }

  func testInvalidWorktreeDirTemplateReadsAsUnset() throws {
    try Data(#"{"version":1,"values":{"font-size":14,"worktree-dir":"~/wt"}}"#.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.fontSize], 14, "同じファイルのほかのキーは読める")
    XCTAssertNil(layer[SettingKeys.worktreeDir])
  }

  func testAgentLaunchCommandsRoundTripAndDropOnlyMalformedKeysWithoutInvokingSh() throws {
    var layer = SettingsLayer()
    layer[SettingKeys.agentCommandClaude] = "CLAUDE_CONFIG_DIR=~/.work claude"
    layer[SettingKeys.agentCommandCodex] = "mise exec -- codex --no-daemon"
    layer[SettingKeys.agentCommandAgy] = "agy --dangerously-skip-permissions"
    SettingsPersistence.saveGlobal(layer)
    XCTAssertEqual(SettingsPersistence.loadGlobal(), layer)

    try Data(
      """
      {"version":1,"values":{
        "font-size":16,
        "agent-command-claude":"  FOO=1 claude  ",
        "agent-command-codex":"codex ;; bad",
        "agent-command-agy":"if true; then agy"
      }}
      """.utf8
    ).write(to: settingsFile())
    let loaded = SettingsPersistence.loadGlobal()
    XCTAssertEqual(loaded[SettingKeys.fontSize], 16, "健全な他設定は落ちない")
    XCTAssertEqual(
      loaded[SettingKeys.agentCommandClaude], "FOO=1 claude", "読出時に前後スペースを正規化する")
    XCTAssertNil(loaded[SettingKeys.agentCommandCodex], "第 1 段違反の 1 キーだけ落ちる")
    XCTAssertEqual(
      loaded[SettingKeys.agentCommandAgy], "if true; then agy",
      "永続読出は第 1 段同期検査のみで /bin/sh -n 外部プロセスを起動しない")
  }

  func testHarnessFallbackConditionsRoundTripAndLegacyKeysAreIgnored() throws {
    var globalLayer = SettingsLayer()
    globalLayer[SettingKeys.harnessFallbackThreshold] = .percent90
    globalLayer[SettingKeys.harnessFallbackOverage] = .afterPlan
    SettingsPersistence.saveGlobal(globalLayer)
    let roundTripped = SettingsPersistence.loadGlobal()
    XCTAssertEqual(roundTripped[SettingKeys.harnessFallbackThreshold], .percent90)
    XCTAssertEqual(roundTripped[SettingKeys.harnessFallbackOverage], .afterPlan)

    try Data(
      #"""
      {"version":1,"values":{"font-size":18,"harness-fallback-threshold":87,
      "harness-fallback-overage":"after-plan","harness-default-agent":"codex",
      "harness-default-model-claude":"claude-opus-4-6"}}
      """#.utf8
    ).write(to: settingsFile())
    let loaded = SettingsPersistence.loadGlobal()
    XCTAssertEqual(loaded[SettingKeys.fontSize], 18, "同層の健全キーは残る")
    XCTAssertEqual(loaded[SettingKeys.harnessFallbackOverage], .afterPlan)
    XCTAssertNil(loaded[SettingKeys.harnessFallbackThreshold], "選択肢外は 1 キーだけ脱落する")
    XCTAssertEqual(
      EffectiveSettings(loaded)[SettingKeys.harnessFallbackThreshold], .limitOnly,
      "脱落後は既定値（上限のみ）")
  }

  func testHarnessApprovalPolicyRoundTripDropsOnlyInvalidAndPreservesInheritance() throws {
    var globalLayer = SettingsLayer()
    globalLayer[SettingKeys.harnessApprovalPolicy] = .ask
    SettingsPersistence.saveGlobal(globalLayer)
    XCTAssertEqual(
      SettingsPersistence.loadGlobal()[SettingKeys.harnessApprovalPolicy], .ask,
      "有効値は round-trip で保持される")

    try Data(
      #"{"version":1,"values":{"font-size":18,"harness-approval-policy":"none"}}"#.utf8
    ).write(to: settingsFile())
    let loadedGlobal = SettingsPersistence.loadGlobal()
    XCTAssertEqual(loadedGlobal[SettingKeys.fontSize], 18, "同層の健全キーは残る")
    XCTAssertNil(loadedGlobal[SettingKeys.harnessApprovalPolicy], "値域外は 1 キーだけ脱落する")
    XCTAssertEqual(EffectiveSettings(loadedGlobal)[SettingKeys.harnessApprovalPolicy], .auto)

    let wsRaw = Data(#"{"font-size":20,"harness-approval-policy":123}"#.utf8)
    let wsOverride = try JSONDecoder().decode(SettingsLayer.self, from: wsRaw)
    XCTAssertEqual(wsOverride[SettingKeys.fontSize], 20, "WS 層の健全キーは残る")
    XCTAssertNil(wsOverride[SettingKeys.harnessApprovalPolicy], "WS 層の型不一致のみ脱落する")
    let effective = EffectiveSettings(globalLayer.overlaid(with: wsOverride))
    XCTAssertEqual(
      effective[SettingKeys.harnessApprovalPolicy], .ask,
      "WS 不正値の脱落後は global の有効値が継承される")
  }
}
