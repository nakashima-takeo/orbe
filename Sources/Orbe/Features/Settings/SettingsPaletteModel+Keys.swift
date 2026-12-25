import Foundation

extension SettingsPaletteModel {
  func activate() {
    switch mode {
    case .root: activateRootRow()
    case .font:
      confirmFilter(rows: fontRows, defaultRowVisible: fontDefaultRowVisible) {
        SettingChange(SettingKeys.fontFamily, $0)
      }
    case .tabTitleFont:
      confirmFilter(rows: fontRows, defaultRowVisible: fontDefaultRowVisible) {
        SettingChange(SettingKeys.tabTitleFontFamily, $0)
      }
    case .emojiFont:
      guard Self.emojiFontModes.indices.contains(render.selected) else { return }
      assign(SettingChange(SettingKeys.emojiFont, Self.emojiFontModes[render.selected]))
      returnToRoot()
    case .theme:
      guard Self.themeModes.indices.contains(render.selected) else { return }
      assign(SettingChange(SettingKeys.theme, Self.themeModes[render.selected]))
      returnToRoot()
    case .agent:
      guard !isDetectingAgent, agents.indices.contains(render.selected) else { return }
      assign(SettingChange(SettingKeys.defaultAgent, agents[render.selected]))
      returnToRoot()
    case .harnessApprovalPolicy:
      confirmHarnessApprovalPolicy()
    case .agentLaunchCommands:
      agentLaunchCommandEditor?.confirm()
    case .agentStates:
      guard AgentStateIcon.Kind.allCases.indices.contains(render.selected) else { return }
      drillIntoState(AgentStateIcon.Kind.allCases[render.selected])
    case .agentIcon(let kind):
      let symbols = AgentStateIcon.curatedSymbols[kind] ?? []
      guard (0...symbols.count).contains(render.selected) else { return }
      let symbol = render.selected == 0 ? nil : symbols[render.selected - 1]
      assign(values.agentStateIconChange(kind: kind, symbol: symbol))
      returnToStates()
    case .worktreeDirPresets:
      activateWorktreeDirPresetRow()
    case .worktreeDirCustom:
      confirmWorktreeDir()
    case .language:
      guard Language.allCases.indices.contains(render.selected) else { return }
      onSelectLanguage(Language.allCases[render.selected])
      returnToRoot()
    case .update:
      activateUpdateRow()
    case .notificationSound:
      activateNotificationSoundRow()
    case .notificationSoundCustom:
      activateNotificationSoundCustomRow()
    case .subpalette:
      activateSubpalette()
    }
  }

  private func activateRootRow() {
    guard visibleRootRows.indices.contains(render.selected) else { return }
    switch visibleRootRows[render.selected] {
    case .scope: toggleScope()
    case .sectionHeader: break
    case .setting(let d):
      switch d.activation {
      case .stepper: break
      case .toggle: toggleValue(d)
      case .drillIn: drillIn(d.id)
      }
    case .agentLaunchCommands: drillIntoAgentLaunchCommands()
    case .harnessFallback: openHarnessFallback()
    case .subpalette(let entry): openSubpalette(entry.id)
    case .language: drillIntoLanguage()
    case .update: drillIntoUpdate()
    case .cmdTapPermission: onOpenAccessibilitySettings()
    }
  }

  private func confirmFilter(
    rows: [String], defaultRowVisible: Bool, change: (String?) -> SettingChange
  ) {
    if defaultRowVisible && render.selected == 0 {
      assign(change(nil))
      returnToRoot()
      return
    }
    let i = render.selected - (defaultRowVisible ? 1 : 0)
    guard rows.indices.contains(i) else { return }
    assign(change(rows[i]))
    returnToRoot()
  }

  func leftArrow() {
    switch mode {
    case .root:
      guard visibleRootRows.indices.contains(render.selected) else { return }
      switch visibleRootRows[render.selected] {
      case .scope: toggleScope()
      case .setting(let d):
        switch d.activation {
        case .stepper: adjustStepper(d, -1)
        case .toggle: toggleValue(d)
        case .drillIn: break
        }
      case .sectionHeader, .agentLaunchCommands, .harnessFallback, .subpalette, .language,
        .update, .cmdTapPermission:
        break
      }
    case .font, .tabTitleFont, .emojiFont, .theme, .agent, .harnessApprovalPolicy, .agentStates,
      .worktreeDirPresets, .language, .update, .notificationSound:
      returnToRoot()
    case .worktreeDirCustom, .agentLaunchCommands:
      break
    case .agentIcon: returnToStates()
    case .notificationSoundCustom: returnToNotificationSound()
    case .subpalette:
      leftArrowSubpalette()
    }
  }

  func rightArrow() -> Bool {
    if case .subpalette = mode {
      return rightArrowSubpalette()
    }
    if case .agentStates = mode {
      activate()
      return true
    }
    if case .update = mode {
      rightArrowUpdateRow()
      return true
    }
    if case .notificationSound = mode {
      guard render.selected == notificationSoundCustomRow else { return false }
      drillIntoNotificationSoundCustom()
      return true
    }
    if case .notificationSoundCustom = mode {
      activate()
      return true
    }
    if case .worktreeDirPresets = mode {
      guard render.selected == worktreeDirCustomRow else { return false }
      drillIntoWorktreeDirCustom()
      return true
    }
    guard case .root = mode, visibleRootRows.indices.contains(render.selected) else { return false }
    switch visibleRootRows[render.selected] {
    case .scope: toggleScope()
    case .sectionHeader: return false
    case .setting(let d):
      switch d.activation {
      case .stepper: adjustStepper(d, 1)
      case .toggle: toggleValue(d)
      case .drillIn: drillIn(d.id)
      }
    case .agentLaunchCommands: drillIntoAgentLaunchCommands()
    case .harnessFallback: openHarnessFallback()
    case .subpalette(let entry): openSubpalette(entry.id)
    case .language: drillIntoLanguage()
    case .update: drillIntoUpdate()
    case .cmdTapPermission: onOpenAccessibilitySettings()
    }
    return true
  }

  func deleteKey() {
    if case .subpalette = mode {
      deleteKeySubpalette()
      return
    }
    guard case .root = mode, values.scope == .workspace,
      visibleRootRows.indices.contains(render.selected)
    else { return }
    switch visibleRootRows[render.selected] {
    case .setting(let d):
      guard values.isOverriddenByWorkspace(d.id) else { return }
      assign(values.clearChange(for: d.id))
      rebuild()
    case .agentLaunchCommands:
      let overridden = values.workspaceOverriddenAgentLaunchCommands
      guard !overridden.isEmpty else { return }
      for command in overridden {
        if let key = SettingKeys.agentLaunchCommand(for: command) {
          assign(SettingChange(key, nil))
        }
      }
      rebuild()
    case .harnessFallback:
      guard clearHarnessFallbackWorkspaceOverrides() else { return }
      rebuild()
    case .scope, .sectionHeader, .subpalette, .language, .update, .cmdTapPermission:
      break
    }
  }

  func optionArrow(up: Bool) -> Bool {
    guard case .subpalette = mode else { return false }
    return optionArrowSubpalette(up: up)
  }

  func handleTab(forward: Bool) -> Bool {
    switch mode {
    case .notificationSound:
      return forward ? togglePreviewEvent() : false
    case .agentLaunchCommands:
      agentLaunchCommandEditor?.cycleTab(forward: forward)
      return true
    case .subpalette:
      return handleTabSubpalette(forward: forward)
    default:
      return false
    }
  }

  private func toggleScope() {
    values.toggleScope()
    rebuild()
  }

  func escape() {
    switch mode {
    case .root:
      settleSubpalette()
      onDismiss()
    case .font, .tabTitleFont, .emojiFont, .theme, .agent, .harnessApprovalPolicy, .agentStates,
      .worktreeDirPresets, .language, .update, .notificationSound:
      returnToRoot()
    case .agentLaunchCommands:
      agentLaunchCommandEditor = nil
      returnToRoot()
    case .agentIcon: returnToStates()
    case .worktreeDirCustom: returnToWorktreeDirPresets()
    case .notificationSoundCustom: returnToNotificationSound()
    case .subpalette:
      if !escapeSubpalette() {
        leaveSubpaletteToRoot()
      }
    }
  }

  func queryChanged() {
    switch mode {
    case .root, .font, .tabTitleFont: break
    case .worktreeDirCustom:
      worktreeDirError = nil
      rebuild()
      return
    case .subpalette:
      queryChangedSubpalette()
      return
    default: return
    }
    cancelPreviewIndicator()
    render.place(0)
    rebuild()
  }

  private func adjustStepper(_ d: SettingDescriptor, _ direction: Int) {
    guard case .intRange(let range, let step, _) = d.domain,
      case .int(let current) = values.effectiveValue(d.id)
    else { return }
    let clamped = min(range.upperBound, max(range.lowerBound, current + direction * step))
    guard clamped != current else { return }
    assign(SettingChange(id: d.id, value: .int(clamped)))
    rebuild()
    previewVolumeChange(d)
  }

  private func toggleValue(_ d: SettingDescriptor) {
    guard case .toggle = d.activation, case .bool(let current) = values.effectiveValue(d.id) else {
      return
    }
    assign(SettingChange(id: d.id, value: .bool(!current)))
    rebuild()
  }
}
