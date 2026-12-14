import SwiftUI

/// 役割割り当て編集面（固定 5〜6 行）およびモデル選択・自由入力面の行構築と候補安全化。
enum HarnessRoleAssignmentRows {
  static let maxCachedModelOptions = 200

  enum AssignmentScopeTab: Int, CaseIterable {
    case global
    case workspace

    func assignment(in resolved: HarnessResolvedRoleAssignment) -> HarnessRoleAssignment? {
      switch self {
      case .global: resolved.globalAssignment
      case .workspace: resolved.workspaceOverride
      }
    }

    func storeScope(workspaceId: UUID) -> HarnessRoleAssignmentScope {
      switch self {
      case .global: .global
      case .workspace: .workspace(workspaceId)
      }
    }
  }

  enum AssignmentEditRowKind: Equatable {
    case banner
    case sectionHeader
    case inheritOrReset
    case cli(HarnessAgentKind)
    case model
  }

  enum ModelPickerRowKind: Equatable {
    case banner
    case cliDefault
    case currentCustom(String)
    case cachedOption(String)
    case createCustom(String)
    case info
  }

  struct SanitizedModelOption: Equatable {
    let value: String
    let displayName: String
    let displayValue: String
  }

  struct AssignmentInput {
    let resolved: HarnessResolvedRoleAssignment
    let scopeTab: AssignmentScopeTab
    let isConfigAvailable: Bool
    let cachedOptionCount: (HarnessAgentKind) -> Int
    let assignmentError: String?
    let l10n: LocalizationStore
  }

  struct ModelPickerInput {
    let query: String
    let currentModel: String?
    let options: [SanitizedModelOption]
    let pickerError: String?
    let l10n: LocalizationStore
  }

  struct AssignmentBuildResult {
    let kinds: [AssignmentEditRowKind]
    let items: [PaletteModel.RowItem]
  }

  struct ModelPickerBuildResult {
    let kinds: [ModelPickerRowKind]
    let items: [PaletteModel.RowItem]
  }

  /// 外部 ACP アダプタ由来のモデル候補を検証・重複排除・件数上限・無害化して返す。
  static func sanitizedCachedOptions(
    from choice: HarnessModelChoice?
  ) -> [SanitizedModelOption] {
    guard let rawOptions = choice?.options, !rawOptions.isEmpty else { return [] }
    var seen: Set<String> = []
    var result: [SanitizedModelOption] = []
    result.reserveCapacity(min(rawOptions.count, maxCachedModelOptions))
    for option in rawOptions {
      guard HarnessCatalogIdentifier.isValidModelName(option.value) else { continue }
      guard seen.insert(option.value).inserted else { continue }
      let safeValue = HarnessTextSanitizer.sanitizeTitle(option.value, limit: 120)
      guard !safeValue.isEmpty else { continue }
      let safeName = HarnessTextSanitizer.sanitizeTitle(option.name, limit: 120)
      let displayName = safeName.isEmpty ? safeValue : safeName
      result.append(
        SanitizedModelOption(
          value: option.value, displayName: displayName, displayValue: safeValue))
      if result.count >= maxCachedModelOptions { break }
    }
    return result
  }

  static func buildScopeSegments(
    resolved: HarnessResolvedRoleAssignment,
    scopeTab: AssignmentScopeTab,
    l10n: LocalizationStore
  ) -> [PaletteModel.Segment] {
    [
      PaletteModel.Segment(
        label: l10n.string(.settingsHarnessRoleGlobalLabel),
        indicator: resolved.globalAssignment != nil ? .saved : .none,
        active: scopeTab == .global),
      PaletteModel.Segment(
        label: l10n.string(.settingsHarnessRoleWsLabel),
        indicator: resolved.workspaceOverride != nil ? .saved : .none,
        active: scopeTab == .workspace),
    ]
  }

  static func buildAssignmentCaption(
    resolved: HarnessResolvedRoleAssignment, l10n: LocalizationStore
  ) -> String {
    guard let assignment = resolved.assignment else {
      return l10n.string(.settingsHarnessAssignCaptionInh)
    }
    let summary = HarnessCatalogPresentation.formatAssignment(assignment, l10n: l10n)
    let sourceLabel = HarnessCatalogPresentation.assignmentSourceLabel(resolved.source, l10n: l10n)
    return l10n.format(.settingsHarnessAssignCaption, summary, sourceLabel)
  }

  static func buildAssignment(_ input: AssignmentInput) -> AssignmentBuildResult {
    var kinds: [AssignmentEditRowKind] = []
    var items: [PaletteModel.RowItem] = []

    if let error = input.assignmentError {
      kinds.append(.banner)
      items.append(PaletteModel.RowItem(label: error, enabled: false, failure: true))
    }
    if !input.isConfigAvailable {
      kinds.append(.banner)
      items.append(
        PaletteModel.RowItem(
          label: input.l10n.string(.settingsHarnessRoleDbUnavail), enabled: false, failure: true))
    }

    let current = input.scopeTab.assignment(in: input.resolved)

    kinds.append(.sectionHeader)
    items.append(
      PaletteModel.RowItem(
        label: input.l10n.string(.settingsHarnessAssignSecCli),
        chevron: false, enabled: false, sectionHeader: true))
    kinds.append(.inheritOrReset)
    items.append(makeInheritOrResetRow(input: input, currentAssignment: current))

    for kind in HarnessAgentKind.allCases {
      let title = (current?.kind == kind ? "● " : "  ") + kind.rawValue
      let content = HarnessCatalogRowContent(
        leading: nil, title: title, showsChevron: false, isEnabled: input.isConfigAvailable)
      kinds.append(.cli(kind))
      items.append(
        PaletteModel.RowItem(
          label: title, chevron: false, enabled: input.isConfigAvailable,
          customContent: AnyView(content)))
    }

    if let currentKind = current?.kind {
      appendModelSection(
        kind: currentKind, model: current?.model, input: input,
        kinds: &kinds, items: &items)
    }

    return AssignmentBuildResult(kinds: kinds, items: items)
  }

  static func buildModelPicker(_ input: ModelPickerInput) -> ModelPickerBuildResult {
    var kinds: [ModelPickerRowKind] = []
    var items: [PaletteModel.RowItem] = []

    if let error = input.pickerError {
      kinds.append(.banner)
      items.append(PaletteModel.RowItem(label: error, enabled: false, failure: true))
    }

    let trimmed = input.query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      appendEmptyQueryRows(input: input, kinds: &kinds, items: &items)
    } else {
      appendFilteredQueryRows(trimmed: trimmed, input: input, kinds: &kinds, items: &items)
    }
    return ModelPickerBuildResult(kinds: kinds, items: items)
  }
}

extension HarnessRoleAssignmentRows {
  private static func appendModelSection(
    kind: HarnessAgentKind,
    model: String?,
    input: AssignmentInput,
    kinds: inout [AssignmentEditRowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let l10n = input.l10n
    kinds.append(.sectionHeader)
    items.append(
      PaletteModel.RowItem(
        label: l10n.format(.settingsHarnessAssignSecModel, kind.rawValue),
        chevron: false, enabled: false, sectionHeader: true))
    let modelDisplay =
      model.map(HarnessCatalogPresentation.safeDisplayName)
      ?? l10n.string(.settingsHarnessRoleModelDefault)
    let title = l10n.format(.settingsHarnessAssignModelRow, modelDisplay)
    let count = input.cachedOptionCount(kind)
    let meta =
      count > 0
      ? l10n.plural(
        count, one: .settingsHarnessAssignOptOne, other: .settingsHarnessAssignOptOther)
      : l10n.string(.settingsHarnessAssignUnconnNote)
    let content = HarnessCatalogRowContent(
      leading: nil, title: title, meta: meta, showsChevron: true,
      isEnabled: input.isConfigAvailable)
    kinds.append(.model)
    items.append(
      PaletteModel.RowItem(
        label: title, chevron: true, enabled: input.isConfigAvailable,
        customContent: AnyView(content)))
  }

  private static func makeInheritOrResetRow(
    input: AssignmentInput,
    currentAssignment: HarnessRoleAssignment?
  ) -> PaletteModel.RowItem {
    let l10n = input.l10n
    switch (input.scopeTab, currentAssignment != nil) {
    case (.global, false):
      let title = "● " + l10n.string(.settingsHarnessRoleInheritParent)
      let content = HarnessCatalogRowContent(
        leading: nil, title: title, showsChevron: false, isEnabled: input.isConfigAvailable)
      return PaletteModel.RowItem(
        label: title, chevron: false, enabled: input.isConfigAvailable,
        customContent: AnyView(content))
    case (.global, true):
      let title = l10n.string(.settingsHarnessAssignResetGlobal)
      let content = HarnessCatalogRowContent(
        leading: AnyView(MarkGlyph(kind: .trash, width: 12, color: Color.theme.textSecondary)),
        title: title, showsChevron: false, isEnabled: input.isConfigAvailable)
      return PaletteModel.RowItem(
        label: title, chevron: false, enabled: input.isConfigAvailable,
        customContent: AnyView(content))
    case (.workspace, false):
      let title = "● " + l10n.string(.settingsHarnessRoleInheritGlobal)
      let globalSummary = HarnessCatalogPresentation.formatAssignment(
        input.resolved.globalAssignment, l10n: l10n)
      let content = HarnessCatalogRowContent(
        leading: nil, title: title, meta: globalSummary, inherited: true, showsChevron: false,
        isEnabled: input.isConfigAvailable)
      return PaletteModel.RowItem(
        label: title, chevron: false, enabled: input.isConfigAvailable, inherited: true,
        customContent: AnyView(content))
    case (.workspace, true):
      let title = l10n.string(.settingsHarnessAssignResetWs)
      let globalSummary = HarnessCatalogPresentation.formatAssignment(
        input.resolved.globalAssignment, l10n: l10n)
      let note = l10n.format(.settingsHarnessAssignResetWsNote, globalSummary)
      let content = HarnessCatalogRowContent(
        leading: AnyView(MarkGlyph(kind: .trash, width: 12, color: Color.theme.textSecondary)),
        title: title, meta: note, showsChevron: false, isEnabled: input.isConfigAvailable)
      return PaletteModel.RowItem(
        label: title, chevron: false, enabled: input.isConfigAvailable,
        customContent: AnyView(content))
    }
  }

  private static func appendEmptyQueryRows(
    input: ModelPickerInput,
    kinds: inout [ModelPickerRowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let defaultPrefix = input.currentModel == nil ? "● " : "  "
    kinds.append(.cliDefault)
    items.append(
      PaletteModel.RowItem(
        label: defaultPrefix + input.l10n.string(.settingsHarnessRoleModelDefLong), chevron: false))

    if let current = input.currentModel, !input.options.contains(where: { $0.value == current }) {
      let safe = HarnessCatalogPresentation.safeDisplayName(current)
      kinds.append(.currentCustom(current))
      items.append(
        PaletteModel.RowItem(
          label: "● " + safe, chevron: false,
          detail: input.l10n.string(.settingsHarnessModelCustomTag)))
    }

    for option in input.options {
      kinds.append(.cachedOption(option.value))
      items.append(makeModelOptionRow(option, currentModel: input.currentModel))
    }

    if input.options.isEmpty {
      kinds.append(.info)
      items.append(
        PaletteModel.RowItem(
          label: input.l10n.string(.settingsHarnessModelUnconnInfo), enabled: false))
    }
  }

  private static func appendFilteredQueryRows(
    trimmed: String,
    input: ModelPickerInput,
    kinds: inout [ModelPickerRowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let isValid = HarnessCatalogIdentifier.isValidModelName(trimmed)
    if !isValid {
      let key: L10nKey =
        trimmed.unicodeScalars.count > HarnessCatalogIdentifier.maxModelScalars
        ? .settingsHarnessModelErrTooLong
        : .settingsHarnessModelErrForbidden
      kinds.append(.banner)
      items.append(
        PaletteModel.RowItem(label: input.l10n.string(key), enabled: false, failure: true))
    }

    let filtered = filterOptions(input.options, query: trimmed.lowercased())
    for option in filtered {
      kinds.append(.cachedOption(option.value))
      items.append(makeModelOptionRow(option, currentModel: input.currentModel))
    }

    if isValid, !input.options.contains(where: { $0.value == trimmed }) {
      let safeTrimmed = HarnessCatalogPresentation.safeDisplayName(trimmed)
      kinds.append(.createCustom(trimmed))
      items.append(
        PaletteModel.RowItem(
          label: input.l10n.format(.settingsHarnessModelCreateFmt, safeTrimmed),
          chevron: false,
          createStyle: true))
    }
  }

  private static func makeModelOptionRow(
    _ option: SanitizedModelOption, currentModel: String?
  ) -> PaletteModel.RowItem {
    let prefix = option.value == currentModel ? "● " : "  "
    let detail = option.displayValue != option.displayName ? option.displayValue : nil
    return PaletteModel.RowItem(
      label: prefix + option.displayName, chevron: false, detail: detail)
  }

  private static func filterOptions(
    _ options: [SanitizedModelOption], query: String
  ) -> [SanitizedModelOption] {
    let matching = options.filter {
      $0.displayName.lowercased().contains(query) || $0.value.lowercased().contains(query)
    }
    let prefix = matching.filter {
      $0.displayName.lowercased().hasPrefix(query) || $0.value.lowercased().hasPrefix(query)
    }
    let rest = matching.filter {
      !$0.displayName.lowercased().hasPrefix(query) && !$0.value.lowercased().hasPrefix(query)
    }
    return prefix + rest
  }
}
