import OrbeSound
import XCTest

@testable import Orbe

final class SettingsRegistryTests: OrbeTestCase {

  func testKeyIsStableForAllSettings() {
    let expected: [(SettingID, String)] = [
      (.fontSize, "font-size"),
      (.backgroundOpacity, "background-opacity"),
      (.backgroundBlur, "background-blur"),
      (.cursorStyleBlink, "cursor-style-blink"),
      (.theme, "theme"),
      (.defaultAgent, "default-agent"),
      (.harnessApprovalPolicy, "harness-approval-policy"),
      (.harnessFallbackThreshold, "harness-fallback-threshold"),
      (.harnessFallbackOverage, "harness-fallback-overage"),
      (.agentCommandClaude, "agent-command-claude"),
      (.agentCommandCodex, "agent-command-codex"),
      (.agentCommandAgy, "agent-command-agy"),
      (.harnessAdapterCommandClaude, "harness-adapter-command-claude"),
      (.harnessAdapterCommandCodex, "harness-adapter-command-codex"),
      (.harnessAdapterCommandAgy, "harness-adapter-command-agy"),
      (.jobDefaultApprovalPolicy, "job-default-approval-policy"),
      (.jobDefaultInteractionPolicy, "job-default-interaction-policy"),
      (.jobDefaultInteractionTimeout, "job-default-interaction-timeout"),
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
    ]
    for (id, key) in expected {
      XCTAssertEqual(SettingsRegistry.descriptor(id).key, key)
    }
    XCTAssertEqual(SettingsRegistry.confKey(.fontSize), "font-size", "confKey は descriptor.key を引く")
    let keys = SettingsRegistry.all.map(\.key)
    XCTAssertEqual(Set(keys).count, SettingsRegistry.all.count, "key は全項目で一意")
  }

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
    XCTAssertEqual(
      SoundRenderer.level(forVolume: volume.range.lowerBound), 0.05, accuracy: 1e-12,
      "値域の下限で合成ゲインが 0.05（-26.02 dB）に落ちる")
    XCTAssertEqual(
      20
        * log10(
          SoundRenderer.level(forVolume: volume.range.lowerBound + volume.step)
            / SoundRenderer.level(forVolume: volume.range.lowerBound)),
      1.3695, accuracy: 1e-4, "1 押しの効きは全域 1.3695 dB")
    for id in [
      SettingID.fontSize, .backgroundOpacity, .notificationSoundVolume,
      .menuBarNotificationDuration,
    ] {
      XCTAssertEqual(SettingsRegistry.descriptor(id).activation, .stepper)
    }
  }

  func testDomainTypeNames() {
    XCTAssertEqual(SettingsRegistry.descriptor(.fontSize).domain.typeName, "int")
    XCTAssertEqual(SettingsRegistry.descriptor(.backgroundBlur).domain.typeName, "bool")
    XCTAssertEqual(SettingsRegistry.descriptor(.theme).domain.typeName, "enum")
    XCTAssertEqual(SettingsRegistry.descriptor(.harnessApprovalPolicy).domain.typeName, "enum")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentStateIcons).domain.typeName, "map")
    XCTAssertEqual(SettingsRegistry.descriptor(.worktreeDir).domain.typeName, "string")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentCommandClaude).domain.typeName, "string")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentCommandCodex).domain.typeName, "string")
    XCTAssertEqual(SettingsRegistry.descriptor(.agentCommandAgy).domain.typeName, "string")
    XCTAssertEqual(SettingsRegistry.descriptor(.harnessFallbackThreshold).domain.typeName, "int")
    XCTAssertEqual(SettingsRegistry.descriptor(.harnessFallbackOverage).domain.typeName, "enum")
    XCTAssertEqual(
      SettingsRegistry.descriptor(.notificationSoundCustomDone).domain.typeName, "map")
  }

  func testNotificationSoundDomainIncludesCustom() {
    guard case .enumeration(let values) = SettingsRegistry.descriptor(.notificationSound).domain
    else { return XCTFail("notification-sound の domain は enumeration") }
    XCTAssertEqual(values, NotificationSound.allCases.map(\.rawValue) + ["custom"])
    XCTAssertNil(
      SettingsRegistry.descriptor(.notificationSound).domain.validate("no-such-sound"),
      "値域外は拒否する")
    XCTAssertEqual(
      SettingsRegistry.descriptor(.notificationSound).domain.validate("custom"), .string("custom"))
  }

  func testCustomSoundDisplayNamesAreRepairedOnlyOnDecode() throws {
    for key in SettingKeys.customSoundSources {
      let domain = SettingsRegistry.descriptor(key.id).domain
      for (name, expected) in [
        ("bell\t\nclip.wav", "bell clip.wav"), ("a\u{7F}b", "ab"), ("\u{9F}", "a.wav"),
        ("", "a.wav"), ("  ", "a.wav"), ("\u{3000}", "a.wav"),
      ] {
        let raw = SettingValue.stringMap(["file": "a.wav", "name": name, "duration": "0.1"])
        XCTAssertNil(CustomSoundSource(settingValue: raw))
        let value = try XCTUnwrap(domain.normalizeForDecode(raw))
        XCTAssertEqual(value, .stringMap(["file": "a.wav", "name": expected, "duration": "0.100"]))
        XCTAssertEqual(CustomSoundSource(settingValue: value)?.settingValue, value)
      }
    }
  }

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
        case .enumeration, .fontFamily, .openEnumeration, .stringMap, .customSoundSource,
          .pathTemplate, .launchCommand, .intChoices:
          break
        case .intRange, .toggle:
          return XCTFail("\(d.id) の drillIn と \(d.domain) の不一致")
        }
      }
    }
  }
}
