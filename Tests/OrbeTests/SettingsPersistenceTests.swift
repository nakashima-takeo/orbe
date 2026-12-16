import XCTest

@testable import Orbe

/// settings.json（新形式 v1）の読み書き検証。旧形式移行は `SettingsMigrationTests`。
final class SettingsPersistenceTests: OrbeTestCase {

  /// 新形式レイヤの round-trip（全型が保たれる）。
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

  /// カスタム音源はディスク上では 3 フィールドの map（file/name/duration）で、往復しても値が動かない。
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

  /// 不正な map（file 欠損・duration が数値でない・duration が 0 以下）は**未設定**として読む
  /// ——parse は 1 箇所（`CustomSoundSource`）に閉じているので、どの経路から来ても同じ規則になる。
  func testMalformedCustomSoundSourceReadsAsUnset() throws {
    for bad in [
      #"{"name":"x","duration":"1.0"}"#,  // file 欠損
      #"{"file":"a.wav","duration":"nope"}"#,  // duration が数値でない
      #"{"file":"a.wav","duration":"0"}"#,  // 長さゼロ
      #"{"file":"../evil.wav","duration":"1.0"}"#,  // ディレクトリを跨ぐ名前
    ] {
      try Data(#"{"version":1,"values":{"notification-sound-custom-done":\#(bad)}}"#.utf8)
        .write(to: settingsFile())
      XCTAssertNil(
        SettingsPersistence.loadGlobal()[SettingKeys.notificationSoundCustomDone], bad)
    }
  }

  /// name だけが欠けている map は未設定にしない（鳴らせる実体はあるので、表示名を file で代替する）。
  func testCustomSoundSourceWithoutNameFallsBackToTheFileName() throws {
    try Data(
      #"{"version":1,"values":{"notification-sound-custom-done":{"file":"a.wav","duration":"2.5"}}}"#
        .utf8
    ).write(to: settingsFile())
    let source = SettingsPersistence.loadGlobal()[SettingKeys.notificationSoundCustomDone]
    XCTAssertEqual(source, CustomSoundSource(file: "a.wav", name: "a.wav", duration: 2.5))
  }

  /// 未知の案名（旧バージョンが書いた値・手書きの誤り）は未設定として読み、実効は既定へ落ちる。
  func testUnknownNotificationSoundReadsAsUnset() throws {
    try Data(#"{"version":1,"values":{"notification-sound":"no-such-sound"}}"#.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertNil(layer[SettingKeys.notificationSound])
    XCTAssertEqual(EffectiveSettings(layer)[SettingKeys.notificationSound], .default)
  }

  /// ディスク表現は canonical key（kebab）＋version マーカー。theme は小文字 rawValue。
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

  /// 未知 key（将来の項目・撤去済み項目）は無視して読む（前方/後方互換）。
  func testUnknownKeysIgnored() throws {
    try Data(#"{"version":1,"values":{"font-size":14,"no-such-key":"x"}}"#.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.fontSize], 14, "既知 key は読める")
  }

  /// 人が手で書いた値域外の int は、読んだ時点で domain の端へ丸まる。
  /// 素通しすると値域は「設定パレット経由でだけ守られる約束」に痩せ、下流が値域を前提にできない。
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

  /// 手で書いた不正な作成先テンプレート（`{slug}` が無い）は、そのキーだけ未設定として読む（実効は既定へ落ちる）。
  /// 素通しすると、どのブランチ名でも作成先が同じになる。新しいブランチで始めるときに、作成先が空いている仮の
  /// ブランチ名を探す処理（`WorktreeProvisionalBranchName`）が終わらない。
  func testInvalidWorktreeDirTemplateReadsAsUnset() throws {
    try Data(#"{"version":1,"values":{"font-size":14,"worktree-dir":"~/wt"}}"#.utf8)
      .write(to: settingsFile())
    let layer = SettingsPersistence.loadGlobal()
    XCTAssertEqual(layer[SettingKeys.fontSize], 14, "同じファイルのほかのキーは読める")
    XCTAssertNil(layer[SettingKeys.worktreeDir])
  }

  /// エージェント起動コマンドは canonical key で往復し、読出時は前後 ASCII スペースを正規化し、
  /// 第 1 段違反・型不一致の 1 キーだけを落として同層の他キーを守る。第 1 段を通る POSIX 構文誤りは
  /// 読出時に `/bin/sh -n` を起こさず通す（起動時永続読出で外部プロセスを起動しない契約）。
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

  /// `harness-default-agent` は正常値が往復し、手編集の不正値は当該 1 キーのみ脱落して同層の他設定と
  /// global の有効値継承を壊さない。
  func testHarnessDefaultAgentDropsOnlyInvalidValueAndPreservesGlobalInheritance() throws {
    var globalLayer = SettingsLayer()
    globalLayer[SettingKeys.harnessDefaultAgent] = "codex"
    SettingsPersistence.saveGlobal(globalLayer)
    XCTAssertEqual(
      SettingsPersistence.loadGlobal()[SettingKeys.harnessDefaultAgent], "codex",
      "有効値は round-trip で保持される")

    // global の不正値 1 キーのみ脱落し、同層の他キーは残る。
    try Data(
      #"{"version":1,"values":{"font-size":18,"harness-default-agent":"harness"}}"#.utf8
    ).write(to: settingsFile())
    let loadedGlobal = SettingsPersistence.loadGlobal()
    XCTAssertEqual(loadedGlobal[SettingKeys.fontSize], 18, "同層の健全キーは残る")
    XCTAssertNil(loadedGlobal[SettingKeys.harnessDefaultAgent], "値域外は 1 キーだけ脱落する")

    // workspace 上書きの不正値が脱落しても、global の有効値が継承される。
    let wsRaw = Data(
      #"{"font-size":20,"harness-default-agent":"invalid-cli"}"#.utf8)
    let wsOverride = try JSONDecoder().decode(SettingsLayer.self, from: wsRaw)
    XCTAssertEqual(wsOverride[SettingKeys.fontSize], 20, "WS 層の健全キーは残る")
    XCTAssertNil(wsOverride[SettingKeys.harnessDefaultAgent], "WS 層の不正値のみ脱落する")
    let effective = EffectiveSettings(globalLayer.overlaid(with: wsOverride))
    XCTAssertEqual(
      effective[SettingKeys.harnessDefaultAgent], "codex",
      "WS 不正値の脱落後は global の有効値が継承される")
  }

  /// `harness-approval-policy` は正常値が往復し、手編集の不正値は当該 1 キーのみ脱落して同層の他設定と
  /// global の有効値継承を壊さない。
  func testHarnessApprovalPolicyRoundTripDropsOnlyInvalidAndPreservesInheritance() throws {
    var globalLayer = SettingsLayer()
    globalLayer[SettingKeys.harnessApprovalPolicy] = .ask
    SettingsPersistence.saveGlobal(globalLayer)
    XCTAssertEqual(
      SettingsPersistence.loadGlobal()[SettingKeys.harnessApprovalPolicy], .ask,
      "有効値は round-trip で保持される")

    // global の不正値 1 キーのみ脱落し、同層の他キーは残る（実効は既定 .auto へ落ちる）。
    try Data(
      #"{"version":1,"values":{"font-size":18,"harness-approval-policy":"none"}}"#.utf8
    ).write(to: settingsFile())
    let loadedGlobal = SettingsPersistence.loadGlobal()
    XCTAssertEqual(loadedGlobal[SettingKeys.fontSize], 18, "同層の健全キーは残る")
    XCTAssertNil(loadedGlobal[SettingKeys.harnessApprovalPolicy], "値域外は 1 キーだけ脱落する")
    XCTAssertEqual(EffectiveSettings(loadedGlobal)[SettingKeys.harnessApprovalPolicy], .auto)

    // workspace 上書きの不正値が脱落しても、global の有効値が継承される。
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
