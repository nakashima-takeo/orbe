import Foundation
import OrbeSound

struct SettingDescriptor {
  let id: SettingID
  let key: String
  let labelKey: L10nKey
  let activation: RootActivation
  let defaultValue: () -> SettingValue?
  let domain: SettingDomain
  let guiConf: ((EffectiveSettings) -> String?)?
  let display: (SettingValue, LocalizationStore) -> String
  let unsetPlaceholderKey: L10nKey?
  var allowsWorkspaceOverride = true

  var isDrillIn: Bool { activation == .drillIn }
}

enum SettingsRegistry {
  static let defaultFontFamily = "JetBrainsMono Nerd Font"

  private static func percentLabel(_ v: SettingValue) -> String {
    if case .int(let n) = v { return "\(n)%" }
    return ""
  }
  private static func boolLabel(_ v: SettingValue, _ store: LocalizationStore) -> String {
    if case .bool(let b) = v { return store.string(b ? .settingsToggleOn : .settingsToggleOff) }
    return ""
  }

  static func secondsLabel(_ v: SettingValue, _ store: LocalizationStore) -> String {
    if case .int(let n) = v { return store.format(.settingsSecondsValue, n) }
    return ""
  }

  private static let customSoundKeys = ["file", "name", "duration"]

  private static func customSoundLabel(_ v: SettingValue, _ store: LocalizationStore) -> String {
    CustomSoundSource(settingValue: v)?.name ?? store.string(.settingsSoundCustomUnset)
  }

  static let all: [SettingDescriptor] =
    [
      SettingDescriptor(
        id: .fontSize, key: "font-size", labelKey: .settingsFontSize, activation: .stepper,
        defaultValue: { .int(12) }, domain: .intRange(6...72, step: 1, unit: "pt"),
        guiConf: { $0.layer[SettingKeys.fontSize].map { "font-size = \($0)" } },
        display: { v, _ in if case .int(let n) = v { return "\(n)pt" } else { return "" } },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .fontFamily, key: "font-family", labelKey: .settingsFontFamily, activation: .drillIn,
        defaultValue: { nil }, domain: .enumeration(values: { FontCatalog.names() }),
        guiConf: {
          $0.layer[SettingKeys.fontFamily].map {
            "font-family = \"\"\nfont-family = \($0)"
          }
        },
        display: { v, _ in if case .string(let s) = v { return s } else { return "" } },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .tabTitleFontFamily, key: "tab-title-font-family", labelKey: .settingsTabTitleFont,
        activation: .drillIn,
        defaultValue: { nil }, domain: .enumeration(values: { [] }),
        guiConf: nil,
        display: { v, _ in if case .string(let s) = v { return s } else { return "" } },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .emojiFont, key: "emoji-font", labelKey: .settingsEmojiFont, activation: .drillIn,
        defaultValue: { .string(EmojiFontMode.noto.rawValue) },
        domain: .enumeration(values: { EmojiFontMode.allCases.map(\.rawValue) }),
        guiConf: { settings in
          switch settings[SettingKeys.emojiFont] {
          case .noto:
            return "font-codepoint-map = \(EmojiPresentationRanges.confValue)=Noto Color Emoji"
          case .apple:
            return nil
          }
        },
        display: { v, store in
          guard case .string(let raw) = v, let mode = EmojiFontMode(rawValue: raw) else {
            return ""
          }
          return store.string(mode.labelKey)
        },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .theme, key: "theme", labelKey: .settingsTheme, activation: .drillIn,
        defaultValue: { .string(ThemeMode.auto.rawValue) },
        domain: .enumeration(values: {
          [ThemeMode.auto.rawValue, ThemeMode.light.rawValue, ThemeMode.dark.rawValue]
        }),
        guiConf: { _ in "theme = light:OrbeLight,dark:OrbeDark" },
        display: { v, _ in
          if case .string(let s) = v {
            return ThemeMode(rawValue: s)?.label ?? s
          } else {
            return ""
          }
        },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .defaultAgent, key: "default-agent", labelKey: .settingsDefaultAgent,
        activation: .drillIn,
        defaultValue: { nil }, domain: .enumeration(values: { [] }),
        guiConf: nil,
        display: { v, store in
          if case .string(let s) = v {
            return AgentLaunchOption.displayName(for: s, l10n: store)
          }
          return ""
        },
        unsetPlaceholderKey: .settingsUnset),
      SettingDescriptor(
        id: .harnessApprovalPolicy, key: "harness-approval-policy",
        labelKey: .settingsHarnessApprovalPolicy, activation: .drillIn,
        defaultValue: { .string(HarnessApprovalPolicy.auto.rawValue) },
        domain: .enumeration(
          values: { HarnessApprovalPolicy.allCases.map(\.rawValue) },
          dropsInvalidOnDecode: true
        ),
        guiConf: nil,
        display: { v, store in
          guard case .string(let raw) = v, let policy = HarnessApprovalPolicy(rawValue: raw) else {
            return ""
          }
          return store.string(policy.labelKey)
        },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .harnessFallbackThreshold, key: "harness-fallback-threshold",
        labelKey: .settingsHarnessFallbackThreshold, activation: .drillIn,
        defaultValue: { HarnessFallbackThreshold.defaultValue.settingValue },
        domain: .intChoices(HarnessFallbackThreshold.allCases.map(\.rawValue), unit: "%"),
        guiConf: nil,
        display: { v, store in
          HarnessFallbackThreshold(settingValue: v).map { $0.label(store) } ?? ""
        },
        unsetPlaceholderKey: nil, allowsWorkspaceOverride: false),
      SettingDescriptor(
        id: .harnessFallbackOverage, key: "harness-fallback-overage",
        labelKey: .settingsHarnessFallbackOverage, activation: .drillIn,
        defaultValue: { HarnessOveragePolicy.defaultValue.settingValue },
        domain: .enumeration(
          values: { HarnessOveragePolicy.allCases.map(\.rawValue) },
          dropsInvalidOnDecode: true
        ),
        guiConf: nil,
        display: { v, store in
          HarnessOveragePolicy(settingValue: v).map { store.string($0.labelKey) } ?? ""
        },
        unsetPlaceholderKey: nil, allowsWorkspaceOverride: false),
      SettingDescriptor(
        id: .backgroundOpacity, key: "background-opacity", labelKey: .settingsBackgroundOpacity,
        activation: .stepper,
        defaultValue: { .int(95) }, domain: .intRange(20...100, step: 1, unit: "%"),
        guiConf: {
          $0.layer[SettingKeys.backgroundOpacity].map {
            String(format: "background-opacity = %.2f", Double($0) / 100)
          }
        },
        display: { v, _ in percentLabel(v) }, unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .backgroundBlur, key: "background-blur", labelKey: .settingsBackgroundBlur,
        activation: .toggle,
        defaultValue: { .bool(true) }, domain: .toggle,
        guiConf: { $0.layer[SettingKeys.backgroundBlur].map { "background-blur = \($0)" } },
        display: boolLabel, unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .cursorStyleBlink, key: "cursor-style-blink", labelKey: .settingsCursorBlink,
        activation: .toggle,
        defaultValue: { .bool(true) }, domain: .toggle,
        guiConf: { $0.layer[SettingKeys.cursorStyleBlink].map { "cursor-style-blink = \($0)" } },
        display: boolLabel, unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .agentStateIcons, key: "agent-state-icons", labelKey: .settingsAgentIcons,
        activation: .drillIn,
        defaultValue: { .stringMap([:]) },
        domain: .stringMap(allowedKeys: { AgentStateIcon.Kind.allCases.map(\.state) }),
        guiConf: nil,
        display: { v, store in
          if case .stringMap(let m) = v {
            let n = AgentStateIcon.decode(m).count
            return n == 0
              ? store.string(.settingsIconsDefault)
              : store.plural(n, one: .settingsIconsCustomOne, other: .settingsIconsCustomOther)
          }
          return ""
        },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .worktreeDir, key: "worktree-dir", labelKey: .settingsWorktreeDir, activation: .drillIn,
        defaultValue: { .string(WorktreePathTemplate.defaultTemplate) },
        domain: .pathTemplate,
        guiConf: nil,
        display: { v, _ in if case .string(let s) = v { return s } else { return "" } },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .notificationSound, key: "notification-sound", labelKey: .settingsNotificationSound,
        activation: .drillIn,
        defaultValue: { AgentSoundChoice.default.settingValue },
        domain: .enumeration(values: { AgentSoundChoice.allRawValues }),
        guiConf: nil,
        display: { v, store in
          guard case .string(let raw) = v, let choice = AgentSoundChoice(rawValue: raw) else {
            return ""
          }
          return store.string(choice.labelKey)
        },
        unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .notificationSoundVolume, key: "notification-sound-volume",
        labelKey: .settingsNotificationSoundVolume, activation: .stepper,
        defaultValue: { .int(SoundRenderer.defaultVolume) },
        domain: .intRange(5...100, step: 5, unit: "%"),
        guiConf: nil,
        display: { v, _ in percentLabel(v) }, unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .notificationSoundEnabled, key: "notification-sound-enabled",
        labelKey: .settingsNotificationSoundEnabled, activation: .toggle,
        defaultValue: { .bool(true) }, domain: .toggle,
        guiConf: nil,
        display: boolLabel, unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .notificationSoundCustomDone, key: "notification-sound-custom-done",
        labelKey: .settingsSoundCustomDoneRow, activation: .drillIn,
        defaultValue: { nil },
        domain: .stringMap(allowedKeys: { customSoundKeys }),
        guiConf: nil,
        display: customSoundLabel, unsetPlaceholderKey: .settingsSoundCustomUnset),
      SettingDescriptor(
        id: .notificationSoundCustomWaiting, key: "notification-sound-custom-waiting",
        labelKey: .settingsSoundCustomWaitingRow, activation: .drillIn,
        defaultValue: { nil },
        domain: .stringMap(allowedKeys: { customSoundKeys }),
        guiConf: nil,
        display: customSoundLabel, unsetPlaceholderKey: .settingsSoundCustomUnset),
      SettingDescriptor(
        id: .notificationSoundCustomWaitingSameAsDone,
        key: "notification-sound-custom-waiting-same-as-done",
        labelKey: .settingsSoundCustomSameAsDone, activation: .toggle,
        defaultValue: { .bool(true) }, domain: .toggle,
        guiConf: nil,
        display: boolLabel, unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .menuBarNotificationDuration, key: "menubar-notification-duration",
        labelKey: .settingsMenuBarNotificationDuration, activation: .stepper,
        defaultValue: { .int(40) }, domain: .intRange(5...180, step: 5, unit: "s"),
        guiConf: nil,
        display: secondsLabel, unsetPlaceholderKey: nil),
      SettingDescriptor(
        id: .scmAutoFetch, key: "scm-auto-fetch", labelKey: .settingsScmAutoFetch,
        activation: .toggle,
        defaultValue: { .bool(true) }, domain: .toggle,
        guiConf: nil,
        display: boolLabel, unsetPlaceholderKey: nil),
    ] + agentLaunchCommands + harnessAdapterCommands + jobDefaults

  static let customSoundSourceIDs = Set(SettingKeys.customSoundSources.map(\.id))

  static let nonRootIDs: Set<SettingID> = [
    .agentCommandClaude, .agentCommandCodex, .agentCommandAgy,
    .harnessAdapterCommandClaude, .harnessAdapterCommandCodex, .harnessAdapterCommandAgy,
    .harnessFallbackThreshold, .harnessFallbackOverage,
    .notificationSoundCustomDone, .notificationSoundCustomWaiting,
    .notificationSoundCustomWaitingSameAsDone,
    .jobDefaultApprovalPolicy, .jobDefaultInteractionPolicy, .jobDefaultInteractionTimeout,
  ]

  static let rootOrder: [SettingDescriptor] =
    [
      SettingID.fontSize, .backgroundOpacity, .backgroundBlur, .cursorStyleBlink, .theme,
      .fontFamily, .tabTitleFontFamily, .emojiFont,
      .defaultAgent, .harnessApprovalPolicy, .agentStateIcons,
      .notificationSound, .notificationSoundVolume, .notificationSoundEnabled,
      .menuBarNotificationDuration,
      .worktreeDir, .scmAutoFetch,
    ].map { id in all.first { $0.id == id }! }

  static func descriptor(_ id: SettingID) -> SettingDescriptor { all.first { $0.id == id }! }

  static func confKey(_ id: SettingID) -> String { descriptor(id).key }

  struct StepperDomain {
    let range: ClosedRange<Int>
    let step: Int
    let unit: String
  }

  static func stepperDomain(_ id: SettingID) -> StepperDomain {
    guard case .intRange(let range, let step, let unit) = descriptor(id).domain else {
      preconditionFailure("\(id) domain must be intRange")
    }
    return StepperDomain(range: range, step: step, unit: unit)
  }
}
