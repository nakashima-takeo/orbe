import Foundation
import OrbeSound

struct ScopedSettingsValues {
  var scope: SettingsScope
  var global: SettingsLayer
  var override: SettingsLayer

  init(
    scope: SettingsScope = .global, global: SettingsLayer = SettingsLayer(),
    override: SettingsLayer = SettingsLayer()
  ) {
    self.scope = scope
    self.global = global
    self.override = override
  }

  func scopeLabel(_ l10n: LocalizationStore) -> String {
    l10n.string(scope == .global ? .settingsScopeGlobal : .settingsScopeWorkspace)
  }

  mutating func toggleScope() { scope = (scope == .global) ? .workspace : .global }

  func isOverriddenByWorkspace(_ id: SettingID) -> Bool { override.value(id) != nil }

  var effectiveLayer: SettingsLayer {
    scope == .workspace ? global.overlaid(with: override) : global
  }

  var effective: EffectiveSettings { EffectiveSettings(effectiveLayer) }

  var activeWorkspaceEffective: EffectiveSettings {
    EffectiveSettings(global.overlaid(with: override))
  }

  func effectiveValue(_ id: SettingID) -> SettingValue? {
    effectiveLayer.value(id) ?? SettingsRegistry.descriptor(id).defaultValue()
  }

  var effFontSize: Int { effective[SettingKeys.fontSize] }
  var effBackgroundOpacity: Int { effective[SettingKeys.backgroundOpacity] }
  var effBackgroundBlur: Bool { effective[SettingKeys.backgroundBlur] }
  var effCursorStyleBlink: Bool { effective[SettingKeys.cursorStyleBlink] }
  var effFontFamily: String? { effective[SettingKeys.fontFamily] }
  var effTabTitleFontFamily: String? { effective[SettingKeys.tabTitleFontFamily] }
  var effEmojiFont: EmojiFontMode { effective[SettingKeys.emojiFont] }
  var effTheme: ThemeMode { effective[SettingKeys.theme] }
  var effWorktreeDir: String { effective[SettingKeys.worktreeDir] }
  var effHarnessApprovalPolicy: HarnessApprovalPolicy {
    effective[SettingKeys.harnessApprovalPolicy]
  }
  var effHarnessFallbackThreshold: HarnessFallbackThreshold {
    effective[SettingKeys.harnessFallbackThreshold]
  }
  var effHarnessFallbackOverage: HarnessOveragePolicy {
    effective[SettingKeys.harnessFallbackOverage]
  }

  static let harnessFallbackConditionIDs: [SettingID] = [
    .harnessFallbackThreshold, .harnessFallbackOverage,
  ]

  var overridesHarnessFallbackConditions: Bool {
    Self.harnessFallbackConditionIDs.contains(where: isOverriddenByWorkspace)
  }

  func effAgentLaunchCommand(for command: String) -> String? {
    effective.agentLaunchCommand(for: command)
  }

  func globalAgentLaunchCommand(for command: String) -> String? {
    SettingKeys.agentLaunchCommand(for: command).flatMap { global[$0] }
  }

  func workspaceAgentLaunchCommand(for command: String) -> String? {
    SettingKeys.agentLaunchCommand(for: command).flatMap { override[$0] }
  }

  var workspaceOverriddenAgentLaunchCommands: [String] {
    AgentCatalog.supported.filter { workspaceAgentLaunchCommand(for: $0) != nil }
  }

  func agentLaunchCommandsSummary(_ l10n: LocalizationStore) -> String {
    let custom = AgentCatalog.supported.filter { effAgentLaunchCommand(for: $0) != nil }
    guard !custom.isEmpty else { return l10n.string(.settingsAgentCmdDefault) }
    return l10n.format(.settingsAgentCmdCustom, custom.joined(separator: ", "))
  }

  func agentLaunchCommandsWorkspaceOverrideNote(_ l10n: LocalizationStore) -> String? {
    guard scope == .global else { return nil }
    let overridden = workspaceOverriddenAgentLaunchCommands
    guard !overridden.isEmpty else { return nil }
    return l10n.format(
      .settingsAgentCmdWsOverrideNote, overridden.joined(separator: ", "))
  }
  var effNotificationSound: AgentSoundChoice { effective[SettingKeys.notificationSound] }
  var effNotificationSoundEnabled: Bool { effective[SettingKeys.notificationSoundEnabled] }
  var effNotificationSoundVolume: Int { effective[SettingKeys.notificationSoundVolume] }
  var effCustomSoundDone: CustomSoundSource? { effective[SettingKeys.notificationSoundCustomDone] }
  var effCustomSoundWaiting: CustomSoundSource? {
    effective[SettingKeys.notificationSoundCustomWaiting]
  }
  var effCustomSoundWaitingSameAsDone: Bool {
    effective[SettingKeys.notificationSoundCustomWaitingSameAsDone]
  }

  var hasUsableCustomSound: Bool {
    AgentSoundEvent.allCases.contains {
      AgentSoundDecision.customSource(event: $0, settings: effective) != nil
    }
  }

  func effSoundSource(choice: AgentSoundChoice, event: AgentSoundEvent) -> ResolvedSource {
    AgentSoundDecision.source(choice: choice, event: event, settings: effective)
  }

  func customSound(file: String) -> CustomSoundSource? {
    [effCustomSoundDone, effCustomSoundWaiting].compactMap { $0 }.first { $0.file == file }
  }

  var effAgentStateIcons: [AgentStateIcon.Kind: String] {
    AgentStateIcon.decode(effective[SettingKeys.agentStateIcons])
  }

  func effSymbol(for kind: AgentStateIcon.Kind) -> String? { effAgentStateIcons[kind] }

  func agentStateIconChange(kind: AgentStateIcon.Kind, symbol: String?) -> SettingChange {
    var map = effAgentStateIcons
    if let symbol { map[kind] = symbol } else { map.removeValue(forKey: kind) }
    return SettingChange(SettingKeys.agentStateIcons, AgentStateIcon.encode(map))
  }

  func effectiveDisplay(_ d: SettingDescriptor, _ l10n: LocalizationStore) -> String? {
    if d.id == .defaultAgent { return nil }
    if d.id == .fontFamily {
      return effFontFamily ?? l10n.format(.settingsDefaultFont, SettingsRegistry.defaultFontFamily)
    }
    if d.id == .tabTitleFontFamily {
      return effTabTitleFontFamily
        ?? l10n.format(.settingsDefaultFont, l10n.string(.settingsTabTitleFontSystemName))
    }
    guard let v = effectiveValue(d.id) else { return nil }
    return d.display(v, l10n)
  }

  func fontResetRowLabel(_ l10n: LocalizationStore) -> String {
    scope == .global
      ? l10n.format(.settingsDefaultFont, SettingsRegistry.defaultFontFamily)
      : l10n.format(
        .settingsInheritGlobal, global[SettingKeys.fontFamily] ?? SettingsRegistry.defaultFontFamily
      )
  }

  func tabTitleFontResetRowLabel(_ l10n: LocalizationStore) -> String {
    let systemName = l10n.string(.settingsTabTitleFontSystemName)
    return scope == .global
      ? l10n.format(.settingsDefaultFont, systemName)
      : l10n.format(.settingsInheritGlobal, global[SettingKeys.tabTitleFontFamily] ?? systemName)
  }

  func workspaceOverrideNote(_ d: SettingDescriptor, _ l10n: LocalizationStore) -> String? {
    guard scope == .global, let v = override.value(d.id) else { return nil }
    return l10n.format(.settingsWorkspaceOverrideNote, d.display(v, l10n))
  }

  mutating func apply(_ change: SettingChange) {
    apply(change, scope: scope)
  }

  mutating func apply(_ change: SettingChange, scope targetScope: SettingsScope) {
    switch targetScope {
    case .global: global.apply(change)
    case .workspace: override.apply(change)
    }
  }

  func clearChange(for id: SettingID) -> SettingChange { SettingChange(id: id, value: nil) }
}
