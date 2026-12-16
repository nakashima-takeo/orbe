import SwiftUI

/// 役割割り当て編集面（固定 5〜6 行）の行構築。
enum HarnessRoleAssignmentRows {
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

  struct AssignmentInput {
    let resolved: HarnessResolvedRoleAssignment
    let scopeTab: AssignmentScopeTab
    let isConfigAvailable: Bool
    let cachedOptionCount: (HarnessAgentKind) -> Int
    let assignmentError: String?
    let l10n: LocalizationStore
  }

  struct AssignmentBuildResult {
    let kinds: [AssignmentEditRowKind]
    let items: [PaletteModel.RowItem]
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
}
