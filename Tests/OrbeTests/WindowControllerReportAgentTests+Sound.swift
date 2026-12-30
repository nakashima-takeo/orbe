import OrbeSound
import OrbeTerminalWire
import XCTest

@testable import Orbe

extension WindowControllerReportAgentTests {
  private func recorder(_ wc: WindowController) throws -> SoundPlayerFake {
    try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake, "隔離ハーネスが再生層をフェイクへ差していない")
  }

  func testSoundReadsOriginWorkspaceOverride() throws {
    let (wc, tabs) = try makeControllerAndTwoActivatedWorkspaces()
    let sound = try recorder(wc)
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.notificationSound, .preset(.glass)))
    wc.settingsStore.applyGlobal(SettingChange(SettingKeys.notificationSoundVolume, 30))
    var originOverride = SettingsLayer()
    originOverride[SettingKeys.notificationSound] = .preset(.steel)
    wc.workspaces[0].settingsOverride = originOverride
    var activeOverride = SettingsLayer()
    activeOverride[SettingKeys.notificationSound] = .preset(.wood)
    activeOverride[SettingKeys.notificationSoundVolume] = 90
    wc.workspaces[1].settingsOverride = activeOverride
    XCTAssertTrue(wc.current === wc.workspaces[1], "前提: アクティブは発信元でない方")

    wc.deliverReport(tab: tabs[0], report: AgentHookReport(agent: "claude", state: "done"))
    XCTAssertEqual(
      sound.played, [SoundPlayerFake.Played.synth(.steel, event: .done, volume: 30)],
      "案は発信元 workspace の上書き、音量は全体の設定で鳴る（アクティブ側の値は使わない）")
  }

  func testPreviewCallbackReachesThePlayer() throws {
    let wc = try launchWithoutFirstRun()
    let sound = try recorder(wc)
    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)

    palette.onPreviewSound?(.synth(.wood), .waiting, 70)
    XCTAssertEqual(sound.played.last, .synth(.wood, event: .waiting, volume: 70))
    XCTAssertEqual(sound.stopCount, 0)

    palette.onPreviewSound?(nil, .waiting, 70)
    XCTAssertEqual(sound.stopCount, 1, "「なし」行は鳴らさず止めるだけ")
    XCTAssertEqual(sound.played.count, 1)
  }

  private func placeSound(_ name: String) throws {
    try Data("wav".utf8).write(to: try XCTUnwrap(CustomSoundStore.url(for: name)))
  }

  private func soundFileNames() throws -> Set<String> {
    let dir = try XCTUnwrap(CustomSoundStore.directoryURL())
    return Set(
      try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .map(\.lastPathComponent))
  }

  func testImportKeepsSoundsReferencedByOtherLayers() throws {
    let (wc, _) = try makeControllerAndTwoActivatedWorkspaces()
    for name in ["ws.wav", "old.wav", "new.wav"] { try placeSound(name) }

    var wsOverride = SettingsLayer()
    wsOverride[SettingKeys.notificationSoundCustomDone] = CustomSoundSource(
      file: "ws.wav", name: "ws.mp3", duration: 1)
    wc.workspaces[0].settingsOverride = wsOverride
    wc.settingsStore.applyGlobal(
      SettingChange(
        SettingKeys.notificationSoundCustomDone,
        CustomSoundSource(file: "old.wav", name: "old.mp3", duration: 1)))

    wc.applySetting(
      SettingChange(
        SettingKeys.notificationSoundCustomDone,
        CustomSoundSource(file: "new.wav", name: "new.mp3", duration: 2)), scope: .global)

    XCTAssertEqual(try soundFileNames(), ["ws.wav", "new.wav"], "参照されなくなった old だけが消える")
  }

  func testClosingWorkspaceReclaimsOnlyItsOwnSound() throws {
    let (wc, _) = try makeControllerAndTwoActivatedWorkspaces()
    for name in ["gone.wav", "kept.wav"] { try placeSound(name) }

    for (index, file) in [(0, "gone.wav"), (1, "kept.wav")] {
      var override = SettingsLayer()
      override[SettingKeys.notificationSoundCustomDone] = CustomSoundSource(
        file: file, name: file, duration: 1)
      wc.workspaces[index].settingsOverride = override
    }

    wc.closeWorkspace(0, origin: .gesture)

    XCTAssertEqual(try soundFileNames(), ["kept.wav"], "残った workspace の上書きが指す音源は消えない")
  }
}
