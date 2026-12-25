import Foundation

extension SettingsPaletteModel {
  private func drillMode(for id: SettingID) -> Mode {
    switch id {
    case .fontFamily: return .font
    case .tabTitleFontFamily: return .tabTitleFont
    case .emojiFont: return .emojiFont
    case .theme: return .theme
    case .defaultAgent: return .agent
    case .harnessApprovalPolicy: return .harnessApprovalPolicy
    case .agentStateIcons: return .agentStates
    case .worktreeDir: return .worktreeDirPresets
    case .notificationSound: return .notificationSound
    case .fontSize, .backgroundOpacity, .backgroundBlur, .cursorStyleBlink,
      .notificationSoundVolume, .notificationSoundEnabled,
      .notificationSoundCustomWaitingSameAsDone, .menuBarNotificationDuration, .scmAutoFetch:
      return .root
    case .notificationSoundCustomDone, .notificationSoundCustomWaiting,
      .agentCommandClaude, .agentCommandCodex, .agentCommandAgy,
      .harnessAdapterCommandClaude, .harnessAdapterCommandCodex, .harnessAdapterCommandAgy,
      .harnessFallbackThreshold, .harnessFallbackOverage,
      .jobDefaultApprovalPolicy, .jobDefaultInteractionPolicy, .jobDefaultInteractionTimeout:
      return .root
    }
  }

  func rootRowIndex(for identity: RootRowIdentity) -> Int? {
    rootRows.firstIndex { $0.identity == identity }
  }

  func rootRowIndex(for id: SettingID) -> Int? {
    rootRowIndex(for: .setting(id))
  }

  func drillIn(_ id: SettingID) {
    rootRowBeforeDrill = .setting(id)
    setMode(drillMode(for: id))
  }

  func drillIntoAgentLaunchCommands() {
    rootRowBeforeDrill = .agentLaunchCommands
    prepareAgentLaunchCommandEditor()
    setMode(.agentLaunchCommands)
  }

  func openHarnessFallback() {
    leaveActiveSubpalette()
    rootRowBeforeDrill = .harnessFallback
    let context = harnessSession?.context
    let controller: any SettingsSubpaletteController = MainActor.assumeIsolated {
      HarnessFallbackSubpaletteController(host: subpaletteHost, context: context)
    }
    activeSubpalette = controller
    setMode(.subpalette)
  }

  func openSubpalette(_ id: SettingsSubpaletteID) {
    guard let entry = harnessEntries.first(where: { $0.id == id }) else { return }
    leaveActiveSubpalette()
    rootRowBeforeDrill = .subpalette(id)
    let controller: any SettingsSubpaletteController = MainActor.assumeIsolated {
      entry.makeController(subpaletteHost)
    }
    activeSubpalette = controller
    setMode(.subpalette)
  }

  func openHarnessAdapters(focusing kind: HarnessAgentKind?) {
    if case .subpalette = mode,
      let controller = activeSubpalette as? HarnessAdaptersSubpaletteController
    {
      MainActor.assumeIsolated { controller.focus(kind: kind) }
      return
    }
    openSubpalette(.harnessAdapters)
    if let controller = activeSubpalette as? HarnessAdaptersSubpaletteController {
      MainActor.assumeIsolated { controller.focus(kind: kind) }
    }
  }

  func drillIntoWorktreeDirCustom() {
    worktreeDirError = nil
    setMode(.worktreeDirCustom, prefill: values.effWorktreeDir)
  }

  func drillIntoNotificationSoundCustom() {
    customSoundError = nil
    setMode(.notificationSoundCustom)
  }

  func returnToNotificationSound() {
    customSoundError = nil
    setMode(.notificationSound, select: notificationSoundCustomRow)
  }

  func returnToWorktreeDirPresets() {
    setMode(.worktreeDirPresets, select: worktreeDirCustomRow)
  }

  func returnToRoot() {
    setMode(.root, select: rootRowIndex(for: rootRowBeforeDrill))
  }

  func drillIntoState(_ kind: AgentStateIcon.Kind) {
    stateRowBeforeDrill = render.selected
    setMode(.agentIcon(kind))
  }

  func returnToStates() {
    setMode(.agentStates, select: stateRowBeforeDrill)
  }

  func drillIntoLanguage() {
    rootRowBeforeDrill = .language
    setMode(.language)
  }

  func drillIntoUpdate() {
    rootRowBeforeDrill = .update
    setMode(.update)
  }
}
