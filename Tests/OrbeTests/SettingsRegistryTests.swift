import OrbeSound
import XCTest

@testable import Orbe

/// 設定レジストリ（SSOT）の宣言的契約と不変条件の検証。App 層・純ロジック。
/// key の安定と一意・`rootOrder`（表示順）・domain と activation の整合を固定する。
final class SettingsRegistryTests: OrbeTestCase {

  // MARK: - key（canonical・SSOT）

  /// key は全項目で固定文字列（config CLI・control config_* が依存する安定 key のリグレッション防止）。
  func testKeyIsStableForAllSettings() {
    let expected: [(SettingID, String)] = [
      (.fontSize, "font-size"),
      (.backgroundOpacity, "background-opacity"),
      (.backgroundBlur, "background-blur"),
      (.cursorStyleBlink, "cursor-style-blink"),
      (.theme, "theme"),
      (.defaultAgent, "default-agent"),
      (.harnessDefaultAgent, "harness-default-agent"),
      (.harnessApprovalPolicy, "harness-approval-policy"),
      (.harnessDefaultModelClaude, "harness-default-model-claude"),
      (.harnessDefaultModelCodex, "harness-default-model-codex"),
      (.harnessDefaultModelAgy, "harness-default-model-agy"),
      (.agentCommandClaude, "agent-command-claude"),
      (.agentCommandCodex, "agent-command-codex"),
      (.agentCommandAgy, "agent-command-agy"),
      (.harnessAdapterCommandClaude, "harness-adapter-command-claude"),
      (.harnessAdapterCommandCodex, "harness-adapter-command-codex"),
      (.harnessAdapterCommandAgy, "harness-adapter-command-agy"),
      (.fontFamily, "font-family"),
      (.tabTitleFontFamily, "tab-title-font-family"),
      (.emojiFont, "emoji-font"),
      (.agentStateIcons, "agent-state-icons"),
      (.worktreeDir, "worktree-dir"),
      (.notificationSound, "notification-sound"),
      (.notificationSoundVolume, "notification-sound-volume"),
      (.notificationSoundEnabled, "notification-sound-enabled"),
      (.notificationSoundCustomDone, "notification-sound-custom-done"),
      (.notificationSoundCustomWaiting, "notification-sound-custom-waiting"),
      (.notificationSoundCustomWaitingSameAsDone, "notification-sound-custom-waiting-same-as-done"),
      (.menuBarNotificationDuration, "menubar-notification-duration"),
      (.scmAutoFetch, "scm-auto-fetch"),
      (.browserLiveAutoOpen, "browser-live-auto-open"),
      (.automationRunRetentionCount, "automation-run-retention-count"),
      (.automationRunRetentionDays, "automation-run-retention-days"),
      (.automationEventRetentionDays, "automation-event-retention-days"),
    ]
    for (id, key) in expected {
      XCTAssertEqual(SettingsRegistry.descriptor(id).key, key)
    }
    XCTAssertEqual(SettingsRegistry.confKey(.fontSize), "font-size", "confKey は descriptor.key を引く")
    let keys = SettingsRegistry.all.map(\.key)
    XCTAssertEqual(Set(keys).count, SettingsRegistry.all.count, "key は全項目で一意")
  }

  // MARK: - domain と activation の整合

  /// fontSize/backgroundOpacity は stepper＋intRange、値域は宣言 1 箇所が持つ。
  func testStepperItemsHaveIntRangeDomain() {
    let fs = SettingsRegistry.stepperDomain(.fontSize)
    XCTAssertEqual(fs.range, 6...72)
    XCTAssertEqual(fs.step, 1)
    XCTAssertEqual(fs.unit, "pt")
    let bo = SettingsRegistry.stepperDomain(.backgroundOpacity)
    XCTAssertEqual(bo.range, 20...100)
    XCTAssertEqual(bo.unit, "%")
    let duration = SettingsRegistry.stepperDomain(.menuBarNotificationDuration)
    XCTAssertEqual(duration.range, 5...180)
    XCTAssertEqual(duration.step, 5)
    XCTAssertEqual(duration.unit, "s")
    let volume = SettingsRegistry.stepperDomain(.notificationSoundVolume)
    XCTAssertEqual(volume.range, 5...100, "下限 5%——無音は音量でなくオン/オフが担う")
    XCTAssertEqual(volume.step, 5)
    XCTAssertEqual(volume.unit, "%")
    // 音量の値域は `SoundRenderer` の dB 等間隔マッピングの錨でもある（別モジュールなので型では繋がらない）。
    // 下限を動かすと最小音量の実効ゲインが、刻みを動かすと 1 押しの効きが、どちらも黙って変わる。
    XCTAssertEqual(
      SoundRenderer.level(forVolume: volume.range.lowerBound), 0.05, accuracy: 1e-12,
      "値域の下限で合成ゲインが 0.05（-26.02 dB）に落ちる")
    XCTAssertEqual(
      20
        * log10(
          SoundRenderer.level(forVolume: volume.range.lowerBound + volume.step)
            / SoundRenderer.level(forVolume: volume.range.lowerBound)),
      1.3695, accuracy: 1e-4, "1 押しの効きは全域 1.3695 dB")
    let runCount = SettingsRegistry.stepperDomain(.automationRunRetentionCount)
    XCTAssertEqual(runCount.range, 1...1000)
    XCTAssertEqual(runCount.step, 1)
    XCTAssertEqual(runCount.unit, "runs")
    for id in [SettingID.automationRunRetentionDays, .automationEventRetentionDays] {
      let days = SettingsRegistry.stepperDomain(id)
      XCTAssertEqual(days.range, 1...365, "\(id)")
      XCTAssertEqual(days.step, 1, "\(id)")
      XCTAssertEqual(days.unit, "days", "\(id)")
    }
    for id in [
      SettingID.fontSize, .backgroundOpacity, .notificationSoundVolume,
      .menuBarNotificationDuration, .automationRunRetentionCount, .automationRunRetentionDays,
      .automationEventRetentionDays,
    ] {
      XCTAssertEqual(SettingsRegistry.descriptor(id).activation, .stepper)
    }
  }

  /// domain の typeName は control config_list の type 提示と一致。
  func testDomainTypeNames() {
    XCTAssertEqual(SettingsRegistry.descriptor(.fontSize).domain.typeName, "int")
    XCTAssertEqual(SettingsRegistry.descriptor(.backgroundBlur).domain.typeName, "bool")
    XCTAssertEqual(SettingsRegistry.descriptor(.theme).domain.typeName, "enum")
    XCTAssertEqual(SettingsRegistry.descriptor(.harnessDefaultAgent).domain.typeName, "enum")
    XCTAssertEqual(SettingsRegistry.descriptor(.harnessApprovalPolicy).domain.typeName, "enum")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentStateIcons).domain.typeName, "map")
    XCTAssertEqual(SettingsRegistry.descriptor(.worktreeDir).domain.typeName, "string")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentCommandClaude).domain.typeName, "string")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentCommandCodex).domain.typeName, "string")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentCommandAgy).domain.typeName, "string")
    XCTAssertEqual(
      SettingsRegistry.descriptor(.harnessDefaultModelClaude).domain.typeName, "string")
    XCTAssertEqual(
      SettingsRegistry.descriptor(.harnessDefaultModelCodex).domain.typeName, "string")
    XCTAssertEqual(
      SettingsRegistry.descriptor(.harnessDefaultModelAgy).domain.typeName, "string")
    XCTAssertEqual(
      SettingsRegistry.descriptor(.notificationSoundCustomDone).domain.typeName, "map")
  }

  /// 通知音の選択は 12 案 ＋ `custom` の閉じた値域（control config_set の membership 検証もここを読む）。
  func testNotificationSoundDomainIncludesCustom() {
    guard case .enumeration(let values, _) = SettingsRegistry.descriptor(.notificationSound).domain
    else { return XCTFail("notification-sound の domain は enumeration") }
    XCTAssertEqual(values(), NotificationSound.allCases.map(\.rawValue) + ["custom"])
    XCTAssertNil(
      SettingsRegistry.descriptor(.notificationSound).domain.validate("no-such-sound"),
      "値域外は拒否する")
    XCTAssertEqual(
      SettingsRegistry.descriptor(.notificationSound).domain.validate("custom"), .string("custom"))
  }

  /// activation と domain の整合を `all` 走査で固定する（項目追加時の誤宣言を test 時に捕捉する不変条件）。
  /// stepper→intRange / toggle→toggle / drillIn→enumeration|stringMap|pathTemplate|launchCommand。
  /// ここが緑でないと runtime で stepperDomain の preconditionFailure・toggle の bool 変換失敗を招く。
  func testActivationAndDomainAgreeForEverySetting() {
    for d in SettingsRegistry.all {
      switch d.activation {
      case .stepper:
        guard case .intRange = d.domain else {
          return XCTFail("\(d.id): activation=stepper は domain=intRange 必須（実際: \(d.domain))")
        }
      case .toggle:
        guard case .toggle = d.domain else {
          return XCTFail("\(d.id): activation=toggle は domain=toggle 必須（実際: \(d.domain))")
        }
      case .drillIn:
        switch d.domain {
        case .enumeration, .stringMap, .pathTemplate, .launchCommand, .modelName: break
        default:
          return XCTFail(
            "\(d.id): activation=drillIn は domain=enumeration|stringMap|pathTemplate|launchCommand|modelName 必須"
          )
        }
      }
    }
  }
}
