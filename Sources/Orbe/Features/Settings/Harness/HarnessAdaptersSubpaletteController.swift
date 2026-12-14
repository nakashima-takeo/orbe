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

  struct ViewedDetailResult {
    let kind: HarnessAgentKind
    let notice: HarnessAdapterCoordinator.Notice?
    let error: HarnessAdapterError?
  }

  let context: HarnessSettingsContext
  let host: SettingsSubpaletteHost

  private(set) var page: Page = .list
  var listRows: [HarnessAdapterRows.ListRowKind] = []
  var detailRows: [HarnessAdapterRows.DetailRowKind] = []
  var detailInfo: HarnessAdapterRows.DetailInfoModel?
  var commandEditor: HarnessAdapterCommandEditorModel?

  var pendingSelectListRow: HarnessAdapterRows.ListRowKind?
  var pendingSelectDetailRow: HarnessAdapterRows.DetailRowKind?
  var copiedGuideText: String?
  var viewedResultBeforeCustomCommand: ViewedDetailResult?
  var viewedRegistryError: HarnessAdapterError?
  var pendingScrollToTop = false
  var lastRenderedDetailBannerSignature: [String] = []
  private var hasLeft = false

  init(context: HarnessSettingsContext, host: SettingsSubpaletteHost) {
    self.context = context
    self.host = host
    context.adapterCoordinator.onMilestoneChange = { [weak self] in
      self?.handleMilestoneChange()
    }
  }

  func willLeave() {
    guard !hasLeft else { return }
    hasLeft = true
    switch page {
    case .list:
      break
    case .detail(let kind):
      context.adapterCoordinator.consumeResult(for: kind)
    case .customCommand(let kind):
      consumeViewedCustomCommandResult(for: kind)
    }
    context.adapterCoordinator.consumeRegistryErrorIfMatching(viewedRegistryError)
    viewedRegistryError = nil
    viewedResultBeforeCustomCommand = nil
    pendingScrollToTop = false
    lastRenderedDetailBannerSignature = []
    context.adapterCoordinator.onMilestoneChange = nil
    commandEditor = nil
  }

  func focus(kind: HarnessAgentKind?) {
    let nextPage: Page = kind.map { .detail($0) } ?? .list
    let previousPage = page
    consumeDetailResultIfLeaving(to: nextPage)
    viewedResultBeforeCustomCommand = nil
    commandEditor = nil
    copiedGuideText = nil
    if let kind {
      page = .detail(kind)
      if previousPage == .detail(kind) {
        pendingSelectDetailRow = selectedDetailRow
      } else {
        pendingSelectDetailRow = nil
        pendingScrollToTop = true
      }
    } else {
      page = .list
      pendingSelectListRow = .adapter(.claude)
      pendingScrollToTop = false
      lastRenderedDetailBannerSignature = []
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
    case .detail(let current):
      guard HarnessAgentKind.allCases.indices.contains(index) else { return }
      let target = HarnessAgentKind.allCases[index]
      guard target != current else { return }
      openDetail(target)
    case .customCommand:
      let scopes = HarnessAdapterCommandEditorModel.scopes
      guard scopes.indices.contains(index) else { return }
      commandEditor?.selectScope(scopes[index])
    }
  }
}

@MainActor
private extension HarnessAdaptersSubpaletteController {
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
    case .mutationUnavailable, .registryError, .sectionHeader:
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
      guard ensureCanMutateAdapters() else { return }
      let status = inspectStatus(for: kind)
      coordinator.install(kind: kind, wasUnavailable: !status.isAvailable)
    case .update:
      guard ensureCanMutateAdapters() else { return }
      coordinator.update(kind: kind)
    case .editCustomCommand:
      openCustomCommand(kind)
    case .uninstall:
      guard ensureCanMutateAdapters() else { return }
      coordinator.uninstall(kind: kind)
    case .copyManualGuide(let text):
      context.copyToClipboard(text)
      copiedGuideText = text
      pendingSelectDetailRow = .copyManualGuide(text)
      host.requestRebuild(refocus: false)
    case .errorBanner, .noticeBanner, .sectionHeader:
      break
    }
  }

  func ensureCanMutateAdapters() -> Bool {
    guard context.adapterCoordinator.canMutateAdapters else {
      host.requestRebuild(refocus: false)
      return false
    }
    return true
  }

  func openDetail(_ kind: HarnessAgentKind) {
    let previousPage = page
    consumeDetailResultIfLeaving(to: .detail(kind))
    viewedResultBeforeCustomCommand = nil
    commandEditor = nil
    copiedGuideText = nil
    page = .detail(kind)
    pendingSelectDetailRow = nil
    if previousPage != .detail(kind) {
      pendingScrollToTop = true
    }
    host.requestRebuild(refocus: true)
  }

  func openCustomCommand(_ kind: HarnessAgentKind) {
    consumeDetailResultIfLeaving(to: .customCommand(kind))
    if case .detail(let current) = page, current == kind {
      let coordinator = context.adapterCoordinator
      viewedResultBeforeCustomCommand = ViewedDetailResult(
        kind: kind,
        notice: coordinator.noticeByKind[kind],
        error: coordinator.errorByKind[kind])
    }
    commandEditor = nil
    page = .customCommand(kind)
    host.requestRebuild(refocus: true)
  }

  func returnToList(selecting kind: HarnessAgentKind) {
    consumeDetailResultIfLeaving(to: .list)
    viewedResultBeforeCustomCommand = nil
    commandEditor = nil
    copiedGuideText = nil
    page = .list
    pendingSelectListRow = .adapter(kind)
    pendingScrollToTop = false
    lastRenderedDetailBannerSignature = []
    host.requestRebuild(refocus: true)
  }

  func returnToDetail(
    kind: HarnessAgentKind, selecting row: HarnessAdapterRows.DetailRowKind
  ) {
    viewedResultBeforeCustomCommand = nil
    commandEditor = nil
    page = .detail(kind)
    pendingSelectDetailRow = row
    host.requestRebuild(refocus: true)
  }

  func consumeDetailResultIfLeaving(to nextPage: Page) {
    switch page {
    case .list:
      break
    case .detail(let current):
      if case .detail(let next) = nextPage, next == current { return }
      if case .customCommand(let next) = nextPage, next == current { return }
      context.adapterCoordinator.consumeResult(for: current)
    case .customCommand(let current):
      if case .detail(let next) = nextPage, next == current { return }
      if case .customCommand(let next) = nextPage, next == current { return }
      consumeViewedCustomCommandResult(for: current)
    }
  }

  func consumeViewedCustomCommandResult(for kind: HarnessAgentKind) {
    guard let viewed = viewedResultBeforeCustomCommand, viewed.kind == kind else {
      viewedResultBeforeCustomCommand = nil
      return
    }
    viewedResultBeforeCustomCommand = nil
    context.adapterCoordinator.consumeResultIfMatching(
      for: kind, notice: viewed.notice, error: viewed.error)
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
}
