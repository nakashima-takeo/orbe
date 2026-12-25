import SwiftUI

/// 「ACP アダプタ」サブパレットの各面描画・状態検査補助。
@MainActor
extension HarnessAdaptersSubpaletteController {
  func renderList(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    let coordinator = context.adapterCoordinator
    let statuses = inspectAllStatuses()
    reconcileResolvedErrors(statuses: statuses)
    viewedRegistryError = coordinator.registryError
    lastRenderedDetailBannerSignature = []
    palette.clearScrollEdgeRequest()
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
    detailInfo = nil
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
    reconcileResolvedErrors(statuses: statuses)
    viewedRegistryError = coordinator.registryError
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
    palette.hint = l10n.string(.harnessAdapterDetailHint)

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
    detailInfo = built.info
    listRows = []
    palette.rows = built.items
    palette.customBody = AnyView(HarnessAdapterDetailInfoView(model: built.info))

    let bannerSignature = Self.detailBannerSignature(kinds: built.kinds, items: built.items)
    let shouldScrollToTop =
      pendingScrollToTop
      || (!bannerSignature.isEmpty && bannerSignature != lastRenderedDetailBannerSignature)
    pendingScrollToTop = false
    lastRenderedDetailBannerSignature = bannerSignature
    if shouldScrollToTop {
      palette.requestScrollEdge(.top)
    }

    let target = pendingSelectDetailRow
    pendingSelectDetailRow = nil
    if let target, let index = detailRows.firstIndex(of: target), built.items[index].enabled {
      return index
    }
    return built.items.firstIndex(where: \.enabled)
  }

  func renderCustomCommand(kind: HarnessAgentKind, into palette: PaletteModel) {
    let editor = ensureCommandEditor(for: kind)
    palette.clearScrollEdgeRequest()
    palette.breadcrumb = host.localization.format(.harnessAdapterCmdBreadcrumb, kind.rawValue)
    palette.caption = ""
    palette.rows = []
    detailInfo = nil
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
      adapterResolver: context.adapterResolver,
      installingKinds: { [coordinator = context.adapterCoordinator] in coordinator.installingKinds }
    )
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

  func reconcileResolvedErrors(statuses: [HarnessAgentKind: HarnessAdapterStatus]) {
    let coordinator = context.adapterCoordinator
    for (kind, status) in statuses {
      coordinator.expireResolvedErrorIfNeeded(for: kind, isAvailable: status.isAvailable)
    }
  }

  func inspectAllStatuses() -> [HarnessAgentKind: HarnessAdapterStatus] {
    let settings = host.effectiveWorkspaceSettings
    let registry = context.adapterCoordinator.registrySnapshot
    let path = context.adapterResolver.pathProvider()
    var result: [HarnessAgentKind: HarnessAdapterStatus] = [:]
    for kind in HarnessAgentKind.allCases {
      result[kind] = context.adapterResolver.inspect(
        for: kind, settings: settings,
        installingKinds: context.adapterCoordinator.installingKinds, path: path, registry: registry)
    }
    return result
  }

  func inspectStatus(for kind: HarnessAgentKind) -> HarnessAdapterStatus {
    context.adapterResolver.inspect(
      for: kind,
      settings: host.effectiveWorkspaceSettings,
      installingKinds: context.adapterCoordinator.installingKinds,
      registry: context.adapterCoordinator.registrySnapshot)
  }

  private static func detailBannerSignature(
    kinds: [HarnessAdapterRows.DetailRowKind],
    items: [PaletteModel.RowItem]
  ) -> [String] {
    zip(kinds, items).compactMap { kind, item in
      switch kind {
      case .errorBanner: "err:\(item.label)"
      case .noticeBanner: "notice:\(item.label)"
      default: nil
      }
    }
  }
}
