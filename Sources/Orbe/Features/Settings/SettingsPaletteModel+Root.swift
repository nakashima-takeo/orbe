import SwiftUI

extension SettingsPaletteModel {
  enum RootSection: CaseIterable, Equatable {
    case appearance
    case agents
    case notifications
    case workflow
    case harness
    case app

    var labelKey: L10nKey {
      switch self {
      case .appearance: .settingsSectionAppearance
      case .agents: .settingsSectionAgents
      case .notifications: .settingsSectionNotifications
      case .workflow: .settingsSectionWorkflow
      case .harness: .settingsSectionHarness
      case .app: .settingsSectionApp
      }
    }
  }

  enum RootRowIdentity: Equatable {
    case scope
    case setting(SettingID)
    case agentLaunchCommands
    case harnessFallback
    case subpalette(SettingsSubpaletteID)
    case language
    case update
    case cmdTapPermission
  }

  static func rootSection(for id: SettingID) -> RootSection? {
    switch id {
    case .fontSize, .backgroundOpacity, .backgroundBlur, .cursorStyleBlink, .theme,
      .fontFamily, .tabTitleFontFamily, .emojiFont:
      .appearance
    case .defaultAgent, .harnessApprovalPolicy, .agentStateIcons:
      .agents
    case .notificationSound, .notificationSoundVolume, .notificationSoundEnabled,
      .menuBarNotificationDuration:
      .notifications
    case .worktreeDir, .scmAutoFetch:
      .workflow
    case .agentCommandClaude, .agentCommandCodex, .agentCommandAgy,
      .harnessAdapterCommandClaude, .harnessAdapterCommandCodex, .harnessAdapterCommandAgy,
      .harnessFallbackThreshold, .harnessFallbackOverage,
      .notificationSoundCustomDone, .notificationSoundCustomWaiting,
      .notificationSoundCustomWaitingSameAsDone,
      .jobDefaultApprovalPolicy, .jobDefaultInteractionPolicy, .jobDefaultInteractionTimeout:
      nil
    }
  }

  var rootRows: [RootRow] {
    var rows: [RootRow] = [.scope]
    let scopedSections: [RootSection] = [.appearance, .agents, .notifications, .workflow]
    for section in scopedSections {
      let descriptors = rootOrder.filter { Self.rootSection(for: $0.id) == section }
      guard !descriptors.isEmpty else { continue }
      rows.append(.sectionHeader(section))
      for descriptor in descriptors {
        rows.append(.setting(descriptor))
        if descriptor.id == .defaultAgent {
          rows.append(.agentLaunchCommands)
          rows.append(.harnessFallback)
        }
      }
    }
    if !harnessEntries.isEmpty {
      rows.append(.sectionHeader(.harness))
      rows.append(contentsOf: harnessEntries.map(RootRow.subpalette))
    }
    rows.append(.sectionHeader(.app))
    rows.append(.language)
    if update != nil { rows.append(.update) }
    if cmdTapPermissionGranted != nil { rows.append(.cmdTapPermission) }
    return rows
  }

  func rebuildRoot() {
    render.fieldVisible = true
    render.fieldIsFilter = true
    render.breadcrumb = nil
    render.placeholder = localization.string(.settingsFilterPlaceholder)
    render.hint =
      values.scope == .workspace
      ? localization.string(.settingsRootHintWorkspace)
      : localization.string(.settingsRootHintGlobal)

    let query = render.query.trimmingCharacters(in: .whitespaces)
    visibleRootRows = query.isEmpty ? rootRows : filteredRootRows(matching: query)

    guard !visibleRootRows.isEmpty else {
      render.rows = [
        PaletteModel.RowItem(label: localization.string(.settingsNoMatch), enabled: false)
      ]
      return
    }
    render.rows = visibleRootRows.map(makeRootRowItem)
  }

  private func filteredRootRows(matching query: String) -> [RootRow] {
    var result: [RootRow] = []
    var currentSection: RootSection?
    var sectionBuffer: [RootRow] = []

    func flushSection() {
      guard !sectionBuffer.isEmpty else { return }
      if let section = currentSection {
        result.append(.sectionHeader(section))
      }
      result.append(contentsOf: sectionBuffer)
      sectionBuffer.removeAll(keepingCapacity: true)
    }

    for row in rootRows {
      if case .sectionHeader(let section) = row {
        flushSection()
        currentSection = section
        continue
      }
      if rootSearchText(row).localizedCaseInsensitiveContains(query) {
        sectionBuffer.append(row)
      }
    }
    flushSection()
    return result
  }

  private func makeRootRowItem(_ row: RootRow) -> PaletteModel.RowItem {
    switch row {
    case .scope:
      return PaletteModel.RowItem(
        label: localization.string(.settingsScopeWord) + "  " + values.scopeLabel(localization),
        chevron: false)
    case .sectionHeader(let section):
      return PaletteModel.RowItem(
        label: localization.string(section.labelKey).uppercased(), chevron: false, enabled: false,
        sectionHeader: true)
    case .setting(let d):
      let inherited = values.scope == .workspace && !values.isOverriddenByWorkspace(d.id)
      let note =
        inherited
        ? localization.string(.settingsInheritedNote)
        : values.workspaceOverrideNote(d, localization)
      return PaletteModel.RowItem(
        label: localization.string(d.labelKey) + "  " + rootValueDisplay(d), chevron: d.isDrillIn,
        inherited: inherited, detail: note)
    case .agentLaunchCommands:
      return makeAggregateRootRowItem(
        labelKey: .settingsAgentCmds,
        summary: values.agentLaunchCommandsSummary(localization),
        hasWorkspaceOverride: !values.workspaceOverriddenAgentLaunchCommands.isEmpty,
        workspaceNote: values.agentLaunchCommandsWorkspaceOverrideNote(localization))
    case .harnessFallback:
      return makeAggregateRootRowItem(
        labelKey: .settingsHarnessFallback,
        summary: harnessFallbackSummary,
        hasWorkspaceOverride: harnessFallbackHasWorkspaceOverride,
        workspaceNote: harnessFallbackWorkspaceOverrideNote)
    case .subpalette(let entry):
      return PaletteModel.RowItem(
        label: localization.string(entry.labelKey), chevron: true,
        detail: entry.detail(localization))
    case .language:
      return PaletteModel.RowItem(
        label: localization.string(.settingsLanguageLabel) + "  "
          + localization.language.displayName,
        chevron: true)
    case .update:
      return PaletteModel.RowItem(
        label: localization.string(.settingsUpdateLabel) + "  v"
          + (update?.currentVersion ?? ""),
        chevron: true)
    case .cmdTapPermission:
      let granted = cmdTapPermissionGranted?() == true
      return PaletteModel.RowItem(
        label: localization.string(.settingsGlobalCmdTapLabel) + "  "
          + localization.string(
            granted ? .settingsGlobalCmdTapGranted : .settingsGlobalCmdTapDenied),
        chevron: false,
        detail: granted ? nil : localization.string(.settingsGlobalCmdTapRestartNote))
    }
  }

  private func makeAggregateRootRowItem(
    labelKey: L10nKey, summary: String, hasWorkspaceOverride: Bool, workspaceNote: String?
  ) -> PaletteModel.RowItem {
    let inherited = values.scope == .workspace && !hasWorkspaceOverride
    let note = inherited ? localization.string(.settingsInheritedNote) : workspaceNote
    return PaletteModel.RowItem(
      label: localization.string(labelKey) + "  " + summary,
      chevron: true, inherited: inherited, detail: note)
  }

  private func rootSearchText(_ row: RootRow) -> String {
    switch row {
    case .scope: return localization.string(.settingsScopeWord)
    case .sectionHeader: return ""
    case .setting(let d): return localization.string(d.labelKey)
    case .agentLaunchCommands: return localization.string(.settingsAgentCmds)
    case .harnessFallback:
      return [
        L10nKey.settingsHarnessFallback, .settingsHarnessFallbackThreshold,
        .settingsHarnessFallbackOverage,
      ].map { localization.string($0) }.joined(separator: "\n")
    case .subpalette(let entry): return localization.string(entry.labelKey)
    case .language: return localization.string(.settingsLanguageLabel)
    case .update: return localization.string(.settingsUpdateLabel)
    case .cmdTapPermission: return localization.string(.settingsGlobalCmdTapLabel)
    }
  }

  private func rootValueDisplay(_ d: SettingDescriptor) -> String {
    if case .defaultAgent = d.id {
      if isDetectingAgent { return localization.string(.onboardingDetecting) }
      return resolvedAgent.map { AgentLaunchOption.displayName(for: $0, l10n: localization) }
        ?? unsetText(d)
    }
    if case .notificationSound = d.id, !values.effNotificationSoundEnabled {
      return localization.string(.settingsNotificationSoundNone)
    }
    return values.effectiveDisplay(d, localization) ?? unsetText(d)
  }

  private func unsetText(_ d: SettingDescriptor) -> String {
    d.unsetPlaceholderKey.map { localization.string($0) } ?? ""
  }
}

extension SettingsPaletteModel.RootRow {
  var identity: SettingsPaletteModel.RootRowIdentity? {
    switch self {
    case .scope: .scope
    case .sectionHeader: nil
    case .setting(let d): .setting(d.id)
    case .agentLaunchCommands: .agentLaunchCommands
    case .harnessFallback: .harnessFallback
    case .subpalette(let entry): .subpalette(entry.id)
    case .language: .language
    case .update: .update
    case .cmdTapPermission: .cmdTapPermission
    }
  }
}
