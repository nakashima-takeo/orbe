import OrbeSound
import SwiftUI

private func agentStateLabel(_ kind: AgentStateIcon.Kind, _ l10n: LocalizationStore) -> String {
  switch kind {
  case .working: return l10n.string(.agentStateWorking)
  case .waiting: return l10n.string(.agentStateWaiting)
  case .done: return l10n.string(.agentStateDone)
  case .idle: return l10n.string(.agentStateIdle)
  case .dormant: return l10n.string(.agentStateDormant)
  }
}

extension SettingsPaletteModel {
  func rebuildTheme() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsThemeBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintApply)
    currentRowIndex = Self.themeModes.firstIndex(of: values.effTheme)
    render.rows = Self.themeModes.indices.map {
      PaletteModel.RowItem(label: marker($0) + Self.themeModes[$0].label)
    }
  }

  func rebuildEmojiFont() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsEmojiFontBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintApply)
    currentRowIndex = Self.emojiFontModes.firstIndex(of: values.effEmojiFont)
    render.rows = Self.emojiFontModes.enumerated().map { i, mode in
      PaletteModel.RowItem(label: marker(i) + localization.string(mode.labelKey))
    }
  }

  var notificationSoundCustomRow: Int { NotificationSound.allCases.count + 1 }

  func rebuildNotificationSound() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsNotificationSoundBreadcrumb)
    render.segments = AgentSoundEvent.allCases.map {
      PaletteModel.Segment(
        id: $0, label: localization.string($0.labelKey), glyph: $0.glyphKind,
        active: $0 == previewEvent)
    }
    render.caption = localization.string(.settingsNotificationSoundCaption)
    render.placeholder = ""
    render.hint = localization.string(.settingsNotificationSoundHint)
    let sounds = NotificationSound.allCases
    currentRowIndex =
      values.effNotificationSoundEnabled
      ? {
        switch values.effNotificationSound {
        case .preset(let sound): return sounds.firstIndex(of: sound).map { $0 + 1 }
        case .custom: return notificationSoundCustomRow
        }
      }() : 0
    render.rows =
      [
        PaletteModel.RowItem(
          label: marker(0) + localization.string(.settingsNotificationSoundOffRow))
      ]
      + sounds.indices.map {
        PaletteModel.RowItem(label: marker($0 + 1) + localization.string(sounds[$0].labelKey))
      }
      + [
        PaletteModel.RowItem(
          label: marker(notificationSoundCustomRow)
            + localization.string(.settingsNotificationSoundCustom),
          chevron: true,
          detail: values.effCustomSoundDone?.name
            ?? localization.string(.settingsSoundCustomUnset))
      ]
  }

  var isDetectingAgent: Bool { guiAgentState.isDetecting }

  func updateDetectedAgents(_ commands: [String], hasResolved: Bool) {
    guard detectedAgents != commands || hasResolvedCatalog != hasResolved else { return }
    let wasDetecting = isDetectingAgent
    let selectedCommand: String?
    if case .agent = mode, !wasDetecting, agents.indices.contains(render.selected) {
      selectedCommand = agents[render.selected]
    } else {
      selectedCommand = nil
    }
    detectedAgents = commands
    hasResolvedCatalog = hasResolved
    switch mode {
    case .root:
      rebuild()
    case .agent:
      rebuild()
      if wasDetecting, !isDetectingAgent {
        render.place(currentRowIndex ?? 0)
        render.clampSelection()
      } else if !wasDetecting, !isDetectingAgent {
        let nextRow = selectedCommand.flatMap { agents.firstIndex(of: $0) }
        render.place(nextRow ?? currentRowIndex ?? 0)
        render.clampSelection()
      }
    default:
      break
    }
  }

  func rebuildAgent() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsAgentBreadcrumb)
    render.placeholder = ""
    guard !isDetectingAgent else {
      currentRowIndex = nil
      render.hint = localization.string(.onboardingHintDetecting)
      render.rows = [
        PaletteModel.RowItem(label: localization.string(.onboardingDetecting), enabled: false)
      ]
      return
    }
    render.hint = localization.string(.settingsSubHintApply)
    currentRowIndex = resolvedAgent.flatMap { agents.firstIndex(of: $0) }
    render.rows = agents.indices.map {
      PaletteModel.RowItem(
        label: marker($0) + AgentLaunchOption.displayName(for: agents[$0], l10n: localization))
    }
  }

  func rebuildFont() {
    rebuildFontFilter(
      names: fontNames, breadcrumb: localization.string(.settingsFontBreadcrumb),
      resetLabel: values.fontResetRowLabel(localization), current: values.effFontFamily)
  }

  func rebuildTabTitleFont() {
    rebuildFontFilter(
      names: allFontNames, breadcrumb: localization.string(.settingsTabTitleFontBreadcrumb),
      resetLabel: values.tabTitleFontResetRowLabel(localization),
      current: values.effTabTitleFontFamily)
  }

  private func rebuildFontFilter(
    names: [String], breadcrumb: String, resetLabel: String, current: String?
  ) {
    render.fieldVisible = true
    render.fieldIsFilter = true
    render.breadcrumb = breadcrumb
    render.placeholder = localization.string(.settingsFontFilterPlaceholder)
    render.hint = localization.string(.settingsFontHint)

    guard !names.isEmpty else {
      fontRows = []
      fontDefaultRowVisible = false
      currentRowIndex = nil
      render.rows = [
        PaletteModel.RowItem(label: localization.string(.settingsNoFonts), enabled: false)
      ]
      return
    }
    let query = render.query.trimmingCharacters(in: .whitespaces)
    fontRows =
      query.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(query) }
    fontDefaultRowVisible = query.isEmpty
    let offset = fontDefaultRowVisible ? 1 : 0
    currentRowIndex =
      if let current {
        fontRows.firstIndex(of: current).map { $0 + offset }
      } else {
        fontDefaultRowVisible ? 0 : nil
      }

    var rows: [PaletteModel.RowItem] = []
    if fontDefaultRowVisible {
      rows.append(PaletteModel.RowItem(label: marker(0) + resetLabel))
    }
    if fontRows.isEmpty {
      rows.append(
        PaletteModel.RowItem(label: localization.string(.settingsNoMatchingFonts), enabled: false))
    } else {
      rows += fontRows.indices.map {
        PaletteModel.RowItem(label: marker($0 + offset) + fontRows[$0])
      }
    }
    render.rows = rows
  }

  func rebuildAgentStates() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsAgentIconsBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintOpen)
    currentRowIndex = nil
    render.rows = AgentStateIcon.Kind.allCases.map { kind in
      PaletteModel.RowItem(
        label: agentStateLabel(kind, localization) + "  " + statePreviewLabel(kind),
        chevron: true,
        leading: AnyView(
          StatusGlyphView(kind: kind, size: 14, symbol: values.effSymbol(for: kind))))
    }
  }

  private func statePreviewLabel(_ kind: AgentStateIcon.Kind) -> String {
    values.effSymbol(for: kind) ?? localization.string(.settingsGlassDefault)
  }

  func rebuildAgentIcon(kind: AgentStateIcon.Kind) {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = "‹ " + agentStateLabel(kind, localization)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintApply)
    let symbols = AgentStateIcon.curatedSymbols[kind] ?? []
    currentRowIndex =
      values.effSymbol(for: kind).flatMap { symbols.firstIndex(of: $0).map { $0 + 1 } } ?? 0
    var rows: [PaletteModel.RowItem] = [
      PaletteModel.RowItem(
        label: marker(0) + localization.string(.settingsGlassDefault),
        leading: AnyView(StatusGlyphView(kind: kind, size: 14)))
    ]
    rows += symbols.indices.map { i in
      PaletteModel.RowItem(
        label: marker(i + 1) + symbols[i],
        leading: AnyView(StatusGlyphView(kind: kind, size: 14, symbol: symbols[i])))
    }
    render.rows = rows
  }

  var worktreeDirCustomRow: Int { WorktreePathTemplate.presets.count }

  func rebuildWorktreeDirPresets() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsWorktreeDirBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintApply)
    let presets = WorktreePathTemplate.presets
    let current = values.effWorktreeDir
    let matched = presets.firstIndex { $0.template == current }
    currentRowIndex = matched ?? worktreeDirCustomRow
    var rows = presets.indices.map { i in
      PaletteModel.RowItem(
        label: marker(i) + localization.string(presets[i].labelKey), detail: presets[i].template)
    }
    rows.append(
      PaletteModel.RowItem(
        label: marker(worktreeDirCustomRow) + localization.string(.settingsWorktreeDirCustom),
        chevron: true, detail: matched == nil ? current : nil))
    render.rows = rows
  }

  private static let worktreeDirVocabulary: [L10nKey] = [
    .settingsWorktreeDirDescParent, .settingsWorktreeDirDescRepo, .settingsWorktreeDirDescRepoPath,
    .settingsWorktreeDirDescSlug, .settingsWorktreeDirDescTilde,
  ]

  func rebuildWorktreeDirCustom() {
    render.fieldVisible = true
    render.fieldIsFilter = false
    render.breadcrumb = "‹ " + localization.string(.settingsWorktreeDirCustom)
    render.placeholder = localization.string(.settingsWorktreeDirPlaceholder)
    render.hint = localization.string(.settingsWorktreeDirHint)
    currentRowIndex = nil
    let notice = worktreeDirNotice.map { [$0] } ?? []
    render.rows = (notice + Self.worktreeDirVocabulary.map { localization.string($0) })
      .map { PaletteModel.RowItem(label: $0, enabled: false) }
  }

  private var worktreeDirNotice: String? {
    if let worktreeDirError { return worktreeDirError }
    let text = render.query.trimmingCharacters(in: .whitespaces)
    if WorktreePathTemplate.validate(text) == nil,
      !WorktreePathTemplate.distinguishesRepository(text)
    {
      return localization.string(.settingsWorktreeDirWarnMissingRepo)
    }
    return nil
  }

  func rebuildLanguage() {
    render.fieldVisible = false
    render.fieldIsFilter = false
    render.breadcrumb = localization.string(.settingsLanguageBreadcrumb)
    render.placeholder = ""
    render.hint = localization.string(.settingsSubHintApply)
    currentRowIndex = Language.allCases.firstIndex(of: localization.language)
    render.rows = Language.allCases.indices.map {
      PaletteModel.RowItem(label: marker($0) + Language.allCases[$0].displayName)
    }
  }

  private func marker(_ row: Int) -> String { row == currentRowIndex ? "● " : "  " }
}
