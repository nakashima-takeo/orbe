import OrbeSound
import XCTest

@testable import Orbe

final class SettingsResolutionTests: OrbeTestCase {

  func testOverlaidOverridesOnlyPresentKeys() {
    var global = SettingsLayer()
    global[SettingKeys.fontSize] = 12
    global[SettingKeys.theme] = .light
    global[SettingKeys.backgroundOpacity] = 90
    var override = SettingsLayer()
    override[SettingKeys.fontSize] = 20
    override[SettingKeys.theme] = .dark

    let merged = global.overlaid(with: override)
    XCTAssertEqual(merged[SettingKeys.fontSize], 20, "override が勝つ")
    XCTAssertEqual(merged[SettingKeys.theme], .dark, "override が勝つ")
    XCTAssertEqual(merged[SettingKeys.backgroundOpacity], 90, "override に無い項目は base を通す")
  }

  func testIsEmpty() {
    XCTAssertTrue(SettingsLayer().isEmpty)
    var layer = SettingsLayer()
    layer[SettingKeys.cursorStyleBlink] = true
    XCTAssertFalse(layer.isEmpty)
  }

  func testUnsetResolvesToTheSpecDefaults() {
    let empty = EffectiveSettings(SettingsLayer())
    XCTAssertEqual(empty[SettingKeys.theme], .auto, "palette/settings: 未設定は Auto")
    XCTAssertEqual(empty[SettingKeys.emojiFont], .noto, "palette/settings: 未設定は Noto")
    XCTAssertEqual(empty[SettingKeys.backgroundBlur], true, "platform/config: ブラーは既定 ON")
    XCTAssertEqual(
      empty[SettingKeys.worktreeDir], "{parent}/{repo}-worktrees/{slug}",
      "palette/worktree: 既定はリポジトリの隣")
    XCTAssertEqual(
      empty[SettingKeys.notificationSound], .preset(.emblem), "agent/sound: 既定の案は紋章")
    XCTAssertEqual(empty[SettingKeys.notificationSoundEnabled], true, "agent/sound: 既定はオン")
    XCTAssertEqual(
      empty[SettingKeys.notificationSoundCustomWaitingSameAsDone], true,
      "agent/sound: 入力待ちも完了と同じ音は既定オン")
    XCTAssertEqual(
      empty[SettingKeys.menuBarNotificationDuration], 40, "chrome/menubar: 表示時間は既定 40 秒")
    XCTAssertEqual(empty[SettingKeys.scmAutoFetch], true, "editor/source-control: 自動 fetch は既定オン")
    XCTAssertEqual(
      empty[SettingKeys.harnessApprovalPolicy], .auto, "agent/harness: 承認ポリシーは既定 auto")
    var layer = SettingsLayer()
    layer[SettingKeys.theme] = .dark
    XCTAssertEqual(EffectiveSettings(layer)[SettingKeys.theme], .dark, "明示値が既定に勝つ")
  }

  func testInitAcceptsValidTypedValues() throws {
    let fs = SettingsRegistry.stepperDomain(.fontSize).range
    XCTAssertEqual(
      SettingChange(key: "font-size", jsonValue: fs.lowerBound),
      SettingChange(SettingKeys.fontSize, fs.lowerBound))
    XCTAssertEqual(
      SettingChange(key: "font-size", jsonValue: fs.upperBound),
      SettingChange(SettingKeys.fontSize, fs.upperBound))

    XCTAssertEqual(
      SettingChange(key: "background-blur", jsonValue: true),
      SettingChange(SettingKeys.backgroundBlur, true))
    XCTAssertEqual(
      SettingChange(key: "cursor-style-blink", jsonValue: false),
      SettingChange(SettingKeys.cursorStyleBlink, false))

    XCTAssertEqual(
      SettingChange(key: "theme", jsonValue: "dark"), SettingChange(SettingKeys.theme, .dark))
    XCTAssertEqual(
      SettingChange(key: "theme", jsonValue: "auto"), SettingChange(SettingKeys.theme, .auto))

    let font = try XCTUnwrap(FontCatalog.names().first, "等幅フォントが 1 つも列挙できない")
    XCTAssertEqual(
      SettingChange(key: "font-family", jsonValue: font),
      SettingChange(SettingKeys.fontFamily, font))

    XCTAssertEqual(
      SettingChange(key: "agent-state-icons", jsonValue: ["working": "gearshape"]),
      SettingChange(SettingKeys.agentStateIcons, ["working": "gearshape"]))
    XCTAssertEqual(
      SettingChange(key: "default-agent", jsonValue: "claude"),
      SettingChange(SettingKeys.defaultAgent, "claude"))

    XCTAssertEqual(
      SettingChange(key: "tab-title-font-family", jsonValue: "存在しないファミリ名"),
      SettingChange(SettingKeys.tabTitleFontFamily, "存在しないファミリ名"))
    XCTAssertEqual(
      SettingChange(key: "emoji-font", jsonValue: "apple"),
      SettingChange(SettingKeys.emojiFont, .apple))
    XCTAssertNil(SettingChange(key: "emoji-font", jsonValue: "twemoji"), "不正 enum")
    XCTAssertEqual(
      SettingChange(key: "harness-approval-policy", jsonValue: "ask"),
      SettingChange(SettingKeys.harnessApprovalPolicy, .ask))
    XCTAssertEqual(
      SettingChange(key: "harness-approval-policy", jsonValue: "auto"),
      SettingChange(SettingKeys.harnessApprovalPolicy, .auto))
    XCTAssertEqual(
      SettingChange(key: "harness-approval-policy", jsonValue: "never"),
      SettingChange(SettingKeys.harnessApprovalPolicy, .never))
    XCTAssertNil(
      SettingChange(key: "harness-approval-policy", jsonValue: "none"), "値域外 enum は拒否")
  }

  func testInitAcceptsNullAsUnset() {
    XCTAssertEqual(
      SettingChange(key: "theme", jsonValue: NSNull()), SettingChange(id: .theme, value: nil))
    XCTAssertEqual(
      SettingChange(key: "font-family", jsonValue: NSNull()),
      SettingChange(id: .fontFamily, value: nil))
    XCTAssertEqual(
      SettingChange(key: "font-size", jsonValue: NSNull()),
      SettingChange(id: .fontSize, value: nil))
    XCTAssertEqual(
      SettingChange(key: "harness-approval-policy", jsonValue: NSNull()),
      SettingChange(id: .harnessApprovalPolicy, value: nil))
  }

  func testInitRejectsUnknownTypeMismatchAndOutOfDomain() {
    XCTAssertNil(SettingChange(key: "no-such-key", jsonValue: 12))

    XCTAssertNil(SettingChange(key: "font-size", jsonValue: "12"), "Int 期待に String")
    XCTAssertNil(SettingChange(key: "background-blur", jsonValue: 1), "Bool 期待に Int")
    XCTAssertNil(SettingChange(key: "theme", jsonValue: 1), "String 期待に Int")
    XCTAssertNil(SettingChange(key: "font-family", jsonValue: 1), "String 期待に Int")
    XCTAssertNil(SettingChange(key: "agent-state-icons", jsonValue: "notamap"), "map 期待に String")

    let fs = SettingsRegistry.stepperDomain(.fontSize).range
    XCTAssertNil(SettingChange(key: "font-size", jsonValue: fs.lowerBound - 1), "下端未満")
    XCTAssertNil(SettingChange(key: "font-size", jsonValue: fs.upperBound + 1), "上端超過")
    let bo = SettingsRegistry.stepperDomain(.backgroundOpacity).range
    XCTAssertNil(SettingChange(key: "background-opacity", jsonValue: bo.lowerBound - 1), "下端未満")
    XCTAssertNil(SettingChange(key: "background-opacity", jsonValue: bo.upperBound + 1), "上端超過")

    XCTAssertNil(SettingChange(key: "theme", jsonValue: ""), "空文字 theme は拒否（解除は null）")
    XCTAssertNil(SettingChange(key: "theme", jsonValue: "solarized"), "不正 enum")
    XCTAssertNil(
      SettingChange(key: "font-family", jsonValue: "__no_such_font__"), "catalog 外 family")
  }

  func testAgentLaunchCommandSettingsOverrideIndependentlyAndValidateOnWrite() {
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "CLAUDE_CONFIG_DIR=~/.work claude"
    global[SettingKeys.agentCommandCodex] = "codex --no-daemon"
    var override = SettingsLayer()
    override[SettingKeys.agentCommandCodex] = "mise exec -- codex --no-daemon"

    let eff = EffectiveSettings(global.overlaid(with: override))
    XCTAssertEqual(eff.agentLaunchCommand(for: "claude"), "CLAUDE_CONFIG_DIR=~/.work claude")
    XCTAssertEqual(eff.agentLaunchCommand(for: "codex"), "mise exec -- codex --no-daemon")
    XCTAssertNil(eff.agentLaunchCommand(for: "agy"))
    XCTAssertNil(eff.agentLaunchCommand(for: "unknown"))

    XCTAssertEqual(
      SettingChange(key: "agent-command-claude", jsonValue: "  FOO=1 claude  "),
      SettingChange(SettingKeys.agentCommandClaude, "FOO=1 claude"),
      "前後の ASCII スペースを正規化して受理する")
    XCTAssertEqual(
      SettingChange(key: "agent-command-codex", jsonValue: NSNull()),
      SettingChange(id: .agentCommandCodex, value: nil),
      "null は解除として受理する")

    for bad: Any in ["", "   ", 123, "claude 'unclosed", "claude ;; echo", "if true; then claude"] {
      XCTAssertNil(
        SettingChange(key: "agent-command-claude", jsonValue: bad),
        "空文字・型不一致・第 1 段/第 2 段構文違反は拒否する: \(bad)")
    }
  }

  func testANumericSettingRefusesABoolean() {
    let key = "job-default-interaction-timeout"
    XCTAssertEqual(
      SettingChange(key: key, jsonValue: 1),
      SettingChange(id: .jobDefaultInteractionTimeout, value: .int(1)))
    XCTAssertNil(SettingChange(key: key, jsonValue: true))
  }

  func testHarnessFallbackConditionsAcceptOnlyDefinedChoices() {
    for value in [100, 95, 90, 85] {
      XCTAssertEqual(
        SettingChange(key: "harness-fallback-threshold", jsonValue: value),
        SettingChange(id: .harnessFallbackThreshold, value: .int(value)))
    }
    for bad: Any in [87, 0, 101, "95", true] {
      XCTAssertNil(
        SettingChange(key: "harness-fallback-threshold", jsonValue: bad),
        "harness-fallback-threshold の選択肢外は拒否する: \(bad)")
    }
    for value in ["never", "after-plan"] {
      XCTAssertEqual(
        SettingChange(key: "harness-fallback-overage", jsonValue: value),
        SettingChange(id: .harnessFallbackOverage, value: .string(value)))
    }
    for bad: Any in ["always", "", 1] {
      XCTAssertNil(
        SettingChange(key: "harness-fallback-overage", jsonValue: bad),
        "harness-fallback-overage の値域外は拒否する: \(bad)")
    }
    XCTAssertEqual(
      SettingChange(key: "harness-fallback-threshold", jsonValue: NSNull()),
      SettingChange(id: .harnessFallbackThreshold, value: nil))

    let unset = EffectiveSettings(SettingsLayer())
    XCTAssertEqual(unset[SettingKeys.harnessFallbackThreshold], .limitOnly)
    XCTAssertEqual(unset[SettingKeys.harnessFallbackOverage], .never)
  }

  func testWorkspaceOverridesOfGlobalOnlySettingsAreIgnored() {
    var global = SettingsLayer()
    global[SettingKeys.harnessFallbackThreshold] = .percent95
    global[SettingKeys.fontSize] = 12
    var override = SettingsLayer()
    override[SettingKeys.harnessFallbackThreshold] = .percent85
    override[SettingKeys.harnessFallbackOverage] = .afterPlan
    override[SettingKeys.fontSize] = 14
    let merged = SettingsStore(global: global).effective(override: override)
    XCTAssertEqual(merged[SettingKeys.harnessFallbackThreshold], .percent95)
    XCTAssertEqual(merged[SettingKeys.harnessFallbackOverage], .never)
    XCTAssertEqual(merged[SettingKeys.fontSize], 14, "ほかの設定の上書きは効く")
  }
}
