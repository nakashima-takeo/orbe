import SwiftUI

/// 「ACP アダプタ」設定サブパレット（一覧 → CLI 詳細 → カスタムコマンド編集の 3 段ドリル）のコントローラ。
@MainActor
final class HarnessAdaptersSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessAdapters

  enum Page: Equatable {
    case list
    case detail(HarnessAgentKind)
    case customCommand(HarnessAgentKind)
  }

  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost

  private(set) var page: Page = .list
  private(set) var listRows: [HarnessAdapterRows.ListRowKind] = []
  private(set) var detailRows: [HarnessAdapterRows.DetailRowKind] = []
  private(set) var commandEditor: HarnessAdapterCommandEditorModel?

  private var pendingSelectListRow: HarnessAdapterRows.ListRowKind?
  private var pendingSelectDetailRow: HarnessAdapterRows.DetailRowKind?
  private var copiedGuideText: String?

  init(context: HarnessSettingsContext, host: SettingsSubpaletteHost) {
    self.context = context
    self.host = host
    context.adapterCoordinator.onMilestoneChange = { [weak self] in
      self?.handleMilestoneChange()
    }
  }

  func willLeave() {
    context.adapterCoordinator.onMilestoneChange = nil
    commandEditor = nil
  }

  func focus(kind: HarnessAgentKind?) {
    commandEditor = nil
    copiedGuideText = nil
    if let kind {
      page = .detail(kind)
      pendingSelectDetailRow = nil
    } else {
      page = .list
      pendingSelectListRow = .adapter(.claude)
    }
    host.requestRebuild(refocus: true)
  }

  func render(into palette: PaletteModel) -> Int? {
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""

    switch page {
    case .list:
      return renderList(into: palette)
    case .detail(let kind):
      return renderDetail(kind: kind, into: palette)
    case .customCommand(let kind):
      renderCustomCommand(kind: kind, into: palette)
      return nil
    }
  }

  func syncChrome(into palette: PaletteModel) {
    guard case .customCommand = page, let editor = commandEditor else { return }
    let l10n = host.localization
    palette.segments = HarnessAdapterRows.buildCommandEditorSegments(editor: editor, l10n: l10n)
    palette.headerPills = HarnessAdapterRows.buildCommandEditorHeaderPills(
      editor: editor, l10n: l10n)
    palette.hint = l10n.string(.harnessAdapterCmdHint)
  }

  func handleActivate() {
    switch page {
    case .list:
      activateListRow()
    case .detail(let kind):
      activateDetailRow(kind: kind)
    case .customCommand:
      commandEditor?.confirm()
    }
  }

  func handleLeft() {
    switch page {
    case .list:
      host.returnToRoot()
    case .detail(let kind):
      returnToList(selecting: kind)
    case .customCommand:
      break
    }
  }

  func handleRight() -> Bool {
    switch page {
    case .list:
      guard case .adapter(let kind) = selectedListRow else { return false }
      openDetail(kind)
      return true
    case .detail(let kind):
      guard case .editCustomCommand = selectedDetailRow else { return false }
      openCustomCommand(kind)
      return true
    case .customCommand:
      return false
    }
  }

  func handleEscape() -> Bool {
    switch page {
    case .list:
      return false
    case .detail(let kind):
      returnToList(selecting: kind)
      return true
    case .customCommand(let kind):
      returnToDetail(kind: kind, selecting: .editCustomCommand)
      return true
    }
  }

  func handleDelete() {
    guard case .detail(let kind) = page else { return }
    let coordinator = context.adapterCoordinator
    guard !coordinator.isOperationActive(for: kind) else { return }
    let status = inspectStatus(for: kind)
    guard status.managedState != .notInstalled else { return }
    coordinator.uninstall(kind: kind)
  }

  func handleTab(forward: Bool) -> Bool {
    switch page {
    case .list:
      return false
    case .detail(let kind):
      let all = HarnessAgentKind.allCases
      guard let idx = all.firstIndex(of: kind) else { return false }
      let next = (idx + (forward ? 1 : all.count - 1)) % all.count
      openDetail(all[next])
      return true
    case .customCommand:
      commandEditor?.cycleScope(forward: forward)
      return true
    }
  }

  func handleTapSegment(_ index: Int) {
    switch page {
    case .list:
      break
    case .detail:
      guard HarnessAgentKind.allCases.indices.contains(index) else { return }
      openDetail(HarnessAgentKind.allCases[index])
    case .customCommand:
      let scopes = HarnessAdapterCommandEditorModel.scopes
      guard scopes.indices.contains(index) else { return }
      commandEditor?.selectScope(scopes[index])
    }
  }
}

@MainActor
private extension HarnessAdaptersSubpaletteController {
  func renderList(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    let coordinator = context.adapterCoordinator
    let statuses = inspectAllStatuses()
    palette.breadcrumb = l10n.string(.harnessAdapterBreadcrumb)
    palette.headerPills = [
      PaletteModel.HeaderPill(label: l10n.string(.harnessAdapterAppWidePill))
    ]
    palette.segments = []
    palette.caption = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(.harnessAdapterListHint)

    let built = HarnessAdapterRows.buildList(
      statuses: statuses,
      workspaceOverrides: host.workspaceOverrideSettings,
      coordinator: coordinator,
      l10n: l10n)
    listRows = built.kinds
    detailRows = []
    palette.rows = built.items

    let target = pendingSelectListRow
    pendingSelectListRow = nil
    if let target, let index = listRows.firstIndex(of: target), built.items[index].enabled {
      return index
    }
    return built.items.firstIndex(where: \.enabled)
  }

  func renderDetail(kind: HarnessAgentKind, into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    let coordinator = context.adapterCoordinator
    let statuses = inspectAllStatuses()
    let status = statuses[kind] ?? inspectStatus(for: kind)
    let wsOverride = host.workspaceOverrideSettings[SettingKeys.harnessAdapterCommand(for: kind)]

    palette.breadcrumb = l10n.format(.harnessAdapterDetailBreadcrumb, kind.rawValue)
    palette.headerPills = [
      PaletteModel.HeaderPill(label: l10n.string(.harnessAdapterAppWidePill))
    ]
    palette.segments = HarnessAdapterRows.buildDetailSegments(
      activeKind: kind, statuses: statuses, coordinator: coordinator)
    palette.caption = HarnessAdapterPresentation.detailCaption(
      kind: kind, status: status, workspaceHasOverride: wsOverride != nil,
      coordinator: coordinator, l10n: l10n)
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    let canDelete =
      !coordinator.isOperationActive(for: kind) && status.managedState != .notInstalled
    palette.hint = l10n.string(
      canDelete ? .harnessAdapterDetailHintDel : .harnessAdapterDetailHint)

    let built = HarnessAdapterRows.buildDetail(
      HarnessAdapterRows.DetailInput(
        kind: kind,
        status: status,
        globalSettings: host.globalSettings,
        workspaceOverrides: host.workspaceOverrideSettings,
        coordinator: coordinator,
        copiedGuideText: copiedGuideText,
        l10n: l10n))
    detailRows = built.kinds
    listRows = []
    palette.rows = built.items

    let target = pendingSelectDetailRow
    pendingSelectDetailRow = nil
    if let target, let index = detailRows.firstIndex(of: target), built.items[index].enabled {
      return index
    }
    return built.items.firstIndex(where: \.enabled)
  }

  func renderCustomCommand(kind: HarnessAgentKind, into palette: PaletteModel) {
    let editor = ensureCommandEditor(for: kind)
    palette.breadcrumb = host.localization.format(.harnessAdapterCmdBreadcrumb, kind.rawValue)
    palette.caption = ""
    palette.rows = []
    palette.customBody = AnyView(HarnessAdapterCommandEditorView(editor: editor))
    palette.customBodyFocusesCard = false
    syncChrome(into: palette)
  }

  func ensureCommandEditor(for kind: HarnessAgentKind) -> HarnessAdapterCommandEditorModel {
    if let existing = commandEditor, existing.kind == kind {
      return existing
    }
    let key = SettingKeys.harnessAdapterCommand(for: kind)
    let editor = HarnessAdapterCommandEditorModel(
      kind: kind,
      globalSaved: host.globalSettings[key],
      workspaceSaved: host.workspaceOverrideSettings[key],
      adapterResolver: context.adapterResolver)
    editor.onApply = { [weak self] change, scope in
      self?.host.applySetting(change, scope: scope)
    }
    editor.onStateChanged = { [weak self] in
      self?.host.requestChromeSync()
    }
    editor.onRequestFocus = { [weak self] in
      self?.host.focus()
    }
    editor.onDismiss = { [weak self] in
      _ = self?.handleEscape()
    }
    commandEditor = editor
    return editor
  }

  func activateListRow() {
    guard let row = selectedListRow else { return }
    let coordinator = context.adapterCoordinator
    switch row {
    case .adapter(let kind):
      openDetail(kind)
    case .registryCheck:
      if coordinator.isFetchingRegistry {
        coordinator.cancelRegistryFetch()
      } else {
        coordinator.fetchRegistry()
      }
    case .registryError, .sectionHeader:
      break
    }
  }

  func activateDetailRow(kind: HarnessAgentKind) {
    guard let row = selectedDetailRow else { return }
    let coordinator = context.adapterCoordinator
    switch row {
    case .cancelOperation:
      coordinator.cancel(kind: kind)
    case .cancelRegistryFetch:
      coordinator.cancelRegistryFetch()
    case .fetchRegistry:
      coordinator.fetchRegistry()
    case .install:
      coordinator.install(kind: kind)
    case .update:
      coordinator.update(kind: kind)
    case .editCustomCommand:
      openCustomCommand(kind)
    case .uninstall:
      coordinator.uninstall(kind: kind)
    case .copyManualGuide(let text):
      context.copyToClipboard(text)
      copiedGuideText = text
      pendingSelectDetailRow = .copyManualGuide(text)
      host.requestRebuild(refocus: false)
    case .errorBanner, .noticeBanner, .sectionHeader, .info:
      break
    }
  }

  func openDetail(_ kind: HarnessAgentKind) {
    commandEditor = nil
    copiedGuideText = nil
    page = .detail(kind)
    pendingSelectDetailRow = nil
    host.requestRebuild(refocus: true)
  }

  func openCustomCommand(_ kind: HarnessAgentKind) {
    commandEditor = nil
    page = .customCommand(kind)
    host.requestRebuild(refocus: true)
  }

  func returnToList(selecting kind: HarnessAgentKind) {
    commandEditor = nil
    copiedGuideText = nil
    page = .list
    pendingSelectListRow = .adapter(kind)
    host.requestRebuild(refocus: true)
  }

  func returnToDetail(
    kind: HarnessAgentKind, selecting row: HarnessAdapterRows.DetailRowKind
  ) {
    commandEditor = nil
    page = .detail(kind)
    pendingSelectDetailRow = row
    host.requestRebuild(refocus: true)
  }

  func handleMilestoneChange() {
    switch page {
    case .list:
      pendingSelectListRow = selectedListRow
      host.requestRebuild(refocus: false)
    case .detail:
      pendingSelectDetailRow = selectedDetailRow
      host.requestRebuild(refocus: false)
    case .customCommand:
      commandEditor?.refreshFallbackStatus()
    }
  }

  var selectedListRow: HarnessAdapterRows.ListRowKind? {
    let index = host.selectedIndex
    guard listRows.indices.contains(index) else { return nil }
    return listRows[index]
  }

  var selectedDetailRow: HarnessAdapterRows.DetailRowKind? {
    let index = host.selectedIndex
    guard detailRows.indices.contains(index) else { return nil }
    return detailRows[index]
  }

  func inspectAllStatuses() -> [HarnessAgentKind: HarnessAdapterStatus] {
    let settings = host.effectiveWorkspaceSettings
    let registry = context.adapterCoordinator.registrySnapshot
    let path = context.adapterResolver.pathProvider()
    var result: [HarnessAgentKind: HarnessAdapterStatus] = [:]
    for kind in HarnessAgentKind.allCases {
      result[kind] = context.adapterResolver.inspect(
        for: kind, settings: settings, path: path, registry: registry)
    }
    return result
  }

  func inspectStatus(for kind: HarnessAgentKind) -> HarnessAdapterStatus {
    context.adapterResolver.inspect(
      for: kind,
      settings: host.effectiveWorkspaceSettings,
      registry: context.adapterCoordinator.registrySnapshot)
  }
}
