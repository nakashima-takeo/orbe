import SwiftUI

/// root（絞り込み入力欄つき一覧）のセクション定義と行組み立て。本体（状態機械）から分離する。
extension SettingsPaletteModel {
  /// 設定パレット root の 6 セクション。上段 4 つはスコープ追従、下段 2 つはスコープ非依存。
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

  /// 潜り前後の選択復元で使う root 行の意味的識別子。
  enum RootRowIdentity: Equatable {
    case scope
    case setting(SettingID)
    case agentLaunchCommands
    case harnessDefaultModels
    case subpalette(SettingsSubpaletteID)
    case language
    case update
    case cmdTapPermission
  }

  /// `SettingID` の全 case を網羅するセクション対応表（`nonRootIDs` は nil）。
  static func rootSection(for id: SettingID) -> RootSection? {
    switch id {
    case .fontSize, .backgroundOpacity, .backgroundBlur, .cursorStyleBlink, .theme,
      .fontFamily, .tabTitleFontFamily, .emojiFont:
      .appearance
    case .defaultAgent, .harnessDefaultAgent, .harnessApprovalPolicy, .agentStateIcons:
      .agents
    case .notificationSound, .notificationSoundVolume, .notificationSoundEnabled,
      .menuBarNotificationDuration:
      .notifications
    case .worktreeDir, .scmAutoFetch, .browserLiveAutoOpen,
      .automationRunRetentionCount, .automationRunRetentionDays, .automationEventRetentionDays:
      .workflow
    case .agentCommandClaude, .agentCommandCodex, .agentCommandAgy,
      .harnessAdapterCommandClaude, .harnessAdapterCommandCodex, .harnessAdapterCommandAgy,
      .harnessDefaultModelClaude, .harnessDefaultModelCodex, .harnessDefaultModelAgy,
      .notificationSoundCustomDone, .notificationSoundCustomWaiting,
      .notificationSoundCustomWaitingSameAsDone:
      nil
    }
  }

  /// root の全行（index 0 は `.scope`、続けてセクション見出し＋項目）。
  var rootRows: [RootRow] {
    var rows: [RootRow] = [.scope]
    let scopedSections: [RootSection] = [.appearance, .agents, .notifications, .workflow]
    for section in scopedSections {
      let descriptors = rootOrder.filter { Self.rootSection(for: $0.id) == section }
      guard !descriptors.isEmpty else { continue }
      rows.append(.sectionHeader(section))
      for descriptor in descriptors {
        rows.append(.setting(descriptor))
        if descriptor.id == .defaultAgent { rows.append(.agentLaunchCommands) }
        if descriptor.id == .harnessDefaultAgent { rows.append(.harnessDefaultModels) }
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
    render.fieldIsFilter = true  // ← を onLeft に回す＝root の stepper/toggle/scope/戻る意味を維持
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

  /// 一致行が 1 件以上あるセクションだけ直前に `.sectionHeader` を差し込んで返す。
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
      // workspace スコープ: 未上書きは「（継承）」＋淡色。global スコープ: WS が上書き中の行は
      // 画面に効いている値を注記する（淡色にはしない——ここでの ↵ の着地点は global 値のまま）。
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
    case .harnessDefaultModels:
      return makeAggregateRootRowItem(
        labelKey: .settingsHarnessDefaultModels,
        summary: values.harnessDefaultModelsSummary(localization),
        hasWorkspaceOverride: !values.workspaceOverriddenHarnessDefaultModels.isEmpty,
        workspaceNote: values.harnessDefaultModelsWorkspaceOverrideNote(localization))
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
      // 権限状態は設定値ではない（読み取り表示のみ）。未許可のときは補足に再起動の注記を出す。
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

  /// root 行の絞り込み対象テキスト（ラベル本体のみ。現在値・（継承）は含めず値変動で一致が揺れない）。
  private func rootSearchText(_ row: RootRow) -> String {
    switch row {
    case .scope: return localization.string(.settingsScopeWord)
    case .sectionHeader: return ""
    case .setting(let d): return localization.string(d.labelKey)
    case .agentLaunchCommands: return localization.string(.settingsAgentCmds)
    case .harnessDefaultModels: return localization.string(.settingsHarnessDefaultModels)
    case .subpalette(let entry): return localization.string(entry.labelKey)
    case .language: return localization.string(.settingsLanguageLabel)
    case .update: return localization.string(.settingsUpdateLabel)
    case .cmdTapPermission: return localization.string(.settingsGlobalCmdTapLabel)
    }
  }

  /// root 設定行の現在値表示（そのスコープの実効値）。defaultAgent は解決済みデフォルト
  /// （初回 CLI 検出待ちで未確定の間は検出中案内）、フォント未設定は既定の実フォント名。
  private func rootValueDisplay(_ d: SettingDescriptor) -> String {
    if case .defaultAgent = d.id {
      if isDetectingAgent { return localization.string(.onboardingDetecting) }
      return resolvedAgent.map { AgentLaunchOption.displayName(for: $0, l10n: localization) }
        ?? unsetText(d)
    }
    // 通知音の行は「今どう鳴るか」を出す。オフのときは案名でなく「なし」——保持している案を出すと、
    // 鳴らない設定なのに鳴りそうに読める。
    if case .notificationSound = d.id, !values.effNotificationSoundEnabled {
      return localization.string(.settingsNotificationSoundNone)
    }
    return values.effectiveDisplay(d, localization) ?? unsetText(d)
  }

  /// drillIn 項目の未設定表示（現在言語）。placeholder キー未設定は空文字。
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
    case .harnessDefaultModels: .harnessDefaultModels
    case .subpalette(let entry): .subpalette(entry.id)
    case .language: .language
    case .update: .update
    case .cmdTapPermission: .cmdTapPermission
    }
  }
}
