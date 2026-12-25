import Foundation
import OrbeJobCore
import OrbeSound

enum SettingID: CaseIterable {
  case fontSize, backgroundOpacity, backgroundBlur, cursorStyleBlink, theme,
    defaultAgent, harnessApprovalPolicy, harnessFallbackThreshold, harnessFallbackOverage,
    agentCommandClaude, agentCommandCodex, agentCommandAgy,
    harnessAdapterCommandClaude, harnessAdapterCommandCodex, harnessAdapterCommandAgy,
    fontFamily, tabTitleFontFamily, emojiFont, agentStateIcons,
    worktreeDir, notificationSound, notificationSoundVolume, notificationSoundEnabled,
    notificationSoundCustomDone, notificationSoundCustomWaiting,
    notificationSoundCustomWaitingSameAsDone, menuBarNotificationDuration, scmAutoFetch,
    jobDefaultApprovalPolicy, jobDefaultInteractionPolicy, jobDefaultInteractionTimeout
}

struct SettingKey<V: SettingConvertible> {
  let id: SettingID
  init(_ id: SettingID) { self.id = id }
}

struct DefaultedSettingKey<V: SettingConvertible> {
  let id: SettingID
  init(_ id: SettingID) { self.id = id }
}

enum SettingKeys {
  static let fontSize = DefaultedSettingKey<Int>(.fontSize)
  static let backgroundOpacity = DefaultedSettingKey<Int>(.backgroundOpacity)
  static let backgroundBlur = DefaultedSettingKey<Bool>(.backgroundBlur)
  static let cursorStyleBlink = DefaultedSettingKey<Bool>(.cursorStyleBlink)
  static let theme = DefaultedSettingKey<ThemeMode>(.theme)
  static let emojiFont = DefaultedSettingKey<EmojiFontMode>(.emojiFont)
  static let agentStateIcons = DefaultedSettingKey<[String: String]>(.agentStateIcons)
  static let worktreeDir = DefaultedSettingKey<String>(.worktreeDir)
  static let notificationSound = DefaultedSettingKey<AgentSoundChoice>(.notificationSound)
  static let notificationSoundVolume = DefaultedSettingKey<Int>(.notificationSoundVolume)
  static let notificationSoundEnabled = DefaultedSettingKey<Bool>(.notificationSoundEnabled)
  static let notificationSoundCustomWaitingSameAsDone = DefaultedSettingKey<Bool>(
    .notificationSoundCustomWaitingSameAsDone)
  static let menuBarNotificationDuration = DefaultedSettingKey<Int>(.menuBarNotificationDuration)
  static let scmAutoFetch = DefaultedSettingKey<Bool>(.scmAutoFetch)
  static let jobDefaultApprovalPolicy = DefaultedSettingKey<HarnessApprovalPolicy>(
    .jobDefaultApprovalPolicy)
  static let jobDefaultInteractionPolicy = DefaultedSettingKey<HarnessPolicies.Interaction>(
    .jobDefaultInteractionPolicy)
  static let jobDefaultInteractionTimeout = DefaultedSettingKey<Int>(.jobDefaultInteractionTimeout)
  static let fontFamily = SettingKey<String>(.fontFamily)
  static let tabTitleFontFamily = SettingKey<String>(.tabTitleFontFamily)
  static let defaultAgent = SettingKey<String>(.defaultAgent)
  static let harnessApprovalPolicy = DefaultedSettingKey<HarnessApprovalPolicy>(
    .harnessApprovalPolicy)
  static let harnessFallbackThreshold = DefaultedSettingKey<HarnessFallbackThreshold>(
    .harnessFallbackThreshold)
  static let harnessFallbackOverage = DefaultedSettingKey<HarnessOveragePolicy>(
    .harnessFallbackOverage)
  static let agentCommandClaude = SettingKey<String>(.agentCommandClaude)
  static let agentCommandCodex = SettingKey<String>(.agentCommandCodex)
  static let agentCommandAgy = SettingKey<String>(.agentCommandAgy)
  static let harnessAdapterCommandClaude = SettingKey<String>(.harnessAdapterCommandClaude)
  static let harnessAdapterCommandCodex = SettingKey<String>(.harnessAdapterCommandCodex)
  static let harnessAdapterCommandAgy = SettingKey<String>(.harnessAdapterCommandAgy)

  static func agentLaunchCommand(for command: String) -> SettingKey<String>? {
    switch command {
    case "claude": agentCommandClaude
    case "codex": agentCommandCodex
    case "agy": agentCommandAgy
    default: nil
    }
  }

  static func harnessAdapterCommand(for kind: HarnessAgentKind) -> SettingKey<String> {
    switch kind {
    case .claude: harnessAdapterCommandClaude
    case .codex: harnessAdapterCommandCodex
    case .agy: harnessAdapterCommandAgy
    }
  }

  static let notificationSoundCustomDone = SettingKey<CustomSoundSource>(
    .notificationSoundCustomDone)
  static let notificationSoundCustomWaiting = SettingKey<CustomSoundSource>(
    .notificationSoundCustomWaiting)

  static let customSoundSources = [notificationSoundCustomDone, notificationSoundCustomWaiting]
}
