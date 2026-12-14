import SwiftUI

/// ACP アダプタ管理サブパレット（一覧面・CLI 詳細面）の行種別・行生成補助。
@MainActor
enum HarnessAdapterRows {
  enum ListRowKind: Equatable {
    case mutationUnavailable
    case registryError
    case sectionHeader
    case adapter(HarnessAgentKind)
    case registryCheck
  }

  enum DetailRowKind: Equatable {
    case errorBanner
    case noticeBanner
    case sectionHeader
    case cancelOperation
    case cancelRegistryFetch
    case fetchRegistry
    case install
    case update
    case editCustomCommand
    case uninstall
    case copyManualGuide(String)
  }

  struct BreakdownItem: Equatable {
    let label: String
    let value: String
  }

  struct DetailInfoModel: Equatable {
    let breakdownTitle: String
    let breakdownItems: [BreakdownItem]
    let breakdownNotes: [String]
    let manualTitle: String
    let manualNotes: [String]
  }

  struct ListBuildResult {
    let kinds: [ListRowKind]
    let items: [PaletteModel.RowItem]
  }

  struct DetailBuildResult {
    let kinds: [DetailRowKind]
    let items: [PaletteModel.RowItem]
    let info: DetailInfoModel
  }

  struct DetailInput {
    let kind: HarnessAgentKind
    let status: HarnessAdapterStatus
    let globalSettings: SettingsLayer
    let workspaceOverrides: SettingsLayer
    let coordinator: HarnessAdapterCoordinator
    let copiedGuideText: String?
    let l10n: LocalizationStore
  }

  static func buildList(
    statuses: [HarnessAgentKind: HarnessAdapterStatus],
    workspaceOverrides: SettingsLayer,
    coordinator: HarnessAdapterCoordinator,
    l10n: LocalizationStore
  ) -> ListBuildResult {
    var kinds: [ListRowKind] = []
    var items: [PaletteModel.RowItem] = []

    if !coordinator.canMutateAdapters {
      kinds.append(.mutationUnavailable)
      items.append(
        PaletteModel.RowItem(
          label: HarnessAdapterPresentation.formattedError(.mutationUnavailable, l10n: l10n),
          enabled: false, failure: true))
    }

    if let regError = coordinator.registryError {
      kinds.append(.registryError)
      items.append(
        PaletteModel.RowItem(
          label: HarnessAdapterPresentation.formattedError(regError, l10n: l10n),
          enabled: false, failure: true))
    }

    kinds.append(.sectionHeader)
    items.append(
      PaletteModel.RowItem(
        label: sectionHeaderLabel(.harnessAdapterListSection, l10n: l10n),
        chevron: false, enabled: false, sectionHeader: true))

    for kind in HarnessAgentKind.allCases {
      guard let status = statuses[kind] else { continue }
      let wsOverride = workspaceOverrides[SettingKeys.harnessAdapterCommand(for: kind)] != nil
      kinds.append(.adapter(kind))
      items.append(
        PaletteModel.RowItem(
          label: kind.rawValue, chevron: false, enabled: true,
          customContent: AnyView(
            HarnessAdapterListRowView(
              kind: kind, status: status, workspaceHasOverride: wsOverride,
              coordinator: coordinator))))
    }

    kinds.append(.sectionHeader)
    items.append(
      PaletteModel.RowItem(
        label: sectionHeaderLabel(.harnessAdapterRegistrySection, l10n: l10n),
        chevron: false, enabled: false, sectionHeader: true))

    kinds.append(.registryCheck)
    items.append(
      PaletteModel.RowItem(
        label: "", chevron: false, enabled: true,
        customContent: AnyView(HarnessAdapterRegistryCheckRow(coordinator: coordinator))))

    return ListBuildResult(kinds: kinds, items: items)
  }

  static func buildDetailSegments(
    activeKind: HarnessAgentKind,
    statuses: [HarnessAgentKind: HarnessAdapterStatus],
    coordinator: HarnessAdapterCoordinator
  ) -> [PaletteModel.Segment] {
    HarnessAgentKind.allCases.map { kind in
      let indicator: PaletteModel.SegmentIndicator
      if coordinator.isOperationActive(for: kind) {
        indicator = .dirty
      } else if statuses[kind]?.isAvailable == true {
        indicator = .saved
      } else {
        indicator = .none
      }
      return PaletteModel.Segment(
        label: kind.rawValue, indicator: indicator, active: kind == activeKind)
    }
  }

  static func buildDetail(_ input: DetailInput) -> DetailBuildResult {
    var kinds: [DetailRowKind] = []
    var items: [PaletteModel.RowItem] = []

    for error in displayErrors(for: input) {
      kinds.append(.errorBanner)
      items.append(
        PaletteModel.RowItem(
          label: HarnessAdapterPresentation.formattedError(error, l10n: input.l10n),
          enabled: false, failure: true))
    }

    let hasRealResolutionError =
      input.status.resolutionError.map { !$0.isMissingAdapter } ?? false
    if !hasRealResolutionError, let notice = input.coordinator.noticeByKind[input.kind] {
      kinds.append(.noticeBanner)
      items.append(
        PaletteModel.RowItem(
          label: HarnessAdapterPresentation.noticeText(notice, l10n: input.l10n),
          enabled: false))
    }

    let manualGuide = HarnessAdapterPresentation.manualGuide(
      kind: input.kind, registrySnapshot: input.coordinator.registrySnapshot, l10n: input.l10n)

    appendActionRows(input, manualGuide: manualGuide, kinds: &kinds, items: &items)
    let info = buildDetailInfo(input, manualGuide: manualGuide)

    return DetailBuildResult(kinds: kinds, items: items, info: info)
  }
}

@MainActor
private extension HarnessAdapterRows {
  static func displayErrors(for input: DetailInput) -> [HarnessAdapterError] {
    var errors: [HarnessAdapterError] = []
    if !input.coordinator.canMutateAdapters {
      errors.append(.mutationUnavailable)
    }
    if let resolutionError = input.status.resolutionError, !resolutionError.isMissingAdapter {
      errors.append(resolutionError)
    }
    if let transientError = transientDisplayError(for: input), !errors.contains(transientError) {
      errors.append(transientError)
    }
    return errors
  }

  static func transientDisplayError(for input: DetailInput) -> HarnessAdapterError? {
    if let opError = input.coordinator.errorByKind[input.kind] {
      return opError
    }
    if let regError = input.coordinator.registryError {
      return regError
    }
    if case .failure(let entryError) = input.coordinator.registrySnapshot?.result(for: input.kind) {
      return entryError
    }
    return nil
  }

  static func appendActionRows(
    _ input: DetailInput,
    manualGuide: HarnessAdapterPresentation.ManualGuide,
    kinds: inout [DetailRowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let l10n = input.l10n
    kinds.append(.sectionHeader)
    items.append(
      PaletteModel.RowItem(
        label: sectionHeaderLabel(.harnessAdapterSectionActions, l10n: l10n),
        chevron: false, enabled: false, sectionHeader: true))

    if input.coordinator.isOperationActive(for: input.kind) {
      kinds.append(.cancelOperation)
      items.append(
        PaletteModel.RowItem(
          label: "", chevron: false, enabled: true,
          customContent: AnyView(
            HarnessAdapterProgressCancelRow(coordinator: input.coordinator, kind: input.kind))))
      appendEditCustomCommandRow(input, kinds: &kinds, items: &items)
      return
    }

    let snapshot = input.coordinator.registrySnapshot
    let entry = snapshot?.entry(for: input.kind)
    appendPrimaryActionRow(input, snapshot: snapshot, entry: entry, kinds: &kinds, items: &items)

    if let snapshot, !input.coordinator.isFetchingRegistry {
      kinds.append(.fetchRegistry)
      items.append(
        PaletteModel.RowItem(
          label: l10n.string(.harnessAdapterRegRecheck),
          chevron: false,
          detail: UpdateLastCheckText.string(snapshot.fetchedAt, l10n)))
    }

    appendEditCustomCommandRow(input, kinds: &kinds, items: &items)

    if input.status.managedState != .notInstalled {
      let inUse = input.coordinator.isKindInUse(input.kind)
      let canMutate = input.coordinator.canMutateAdapters
      kinds.append(.uninstall)
      items.append(
        PaletteModel.RowItem(
          label: l10n.string(.harnessAdapterActionUninstall),
          chevron: false,
          enabled: canMutate,
          leading: canMutate
            ? AnyView(MarkGlyph(kind: .trash, width: 12, color: Color.theme.textSecondary))
            : nil,
          detail: l10n.string(
            inUse ? .harnessAdapterUninstallInUse : .harnessAdapterUninstallDetail)))
    }

    if let copyGuide = manualGuide.copyGuide {
      kinds.append(.copyManualGuide(copyGuide.copyText))
      items.append(
        PaletteModel.RowItem(
          label: copyGuide.title, chevron: false, enabled: true,
          customContent: AnyView(
            HarnessAdapterCopyGuideRow(
              title: copyGuide.title,
              subtitle: copyGuide.displayValue,
              copied: input.copiedGuideText == copyGuide.copyText))))
    }
  }

  static func appendPrimaryActionRow(
    _ input: DetailInput,
    snapshot: HarnessRegistrySnapshot?,
    entry: HarnessRegistryEntry?,
    kinds: inout [DetailRowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let l10n = input.l10n
    if input.coordinator.isFetchingRegistry {
      let labelKey: L10nKey =
        input.coordinator.isCancellingRegistryFetch
        ? .harnessAdapterCancelling : .harnessAdapterRegCheckingDetail
      kinds.append(.cancelRegistryFetch)
      items.append(
        PaletteModel.RowItem(
          label: l10n.string(labelKey),
          chevron: false,
          leading: AnyView(StatusGlyphView(kind: .working, size: 10))))
      return
    }
    guard snapshot != nil else {
      kinds.append(.fetchRegistry)
      items.append(
        PaletteModel.RowItem(
          label: l10n.string(.harnessAdapterRegCheck),
          chevron: false,
          detail: l10n.string(.harnessAdapterRegCheckDetail)))
      return
    }
    guard let entry else { return }
    appendRegistryPrimaryAction(input, entry: entry, kinds: &kinds, items: &items)
  }

  static func appendRegistryPrimaryAction(
    _ input: DetailInput,
    entry: HarnessRegistryEntry,
    kinds: inout [DetailRowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let l10n = input.l10n
    let canMutate = input.coordinator.canMutateAdapters
    let distDetail = distributionDetail(
      entry: entry, toolchain: input.status.nodeToolchain, l10n: l10n)
    switch (input.status.managedState, input.status.updateState) {
    case (.notInstalled, _):
      kinds.append(.install)
      items.append(
        PaletteModel.RowItem(
          label: l10n.format(.harnessAdapterActionInstall, entry.version.description),
          chevron: false, enabled: canMutate, detail: distDetail))
    case (.corrupt(.corruptManagedAdapter), _):
      kinds.append(.install)
      items.append(
        PaletteModel.RowItem(
          label: l10n.format(.harnessAdapterActionRepair, entry.version.description),
          chevron: false, enabled: canMutate, detail: distDetail))
    case (.installed(let manifest), .updateAvailable(_, let latest)):
      if case .binary = manifest.distribution, case .npx = entry.distribution {
        break
      }
      let detail = l10n.format(
        .harnessAdapterUpdateDetail, manifest.version.description, latest.description)
      kinds.append(.update)
      items.append(
        PaletteModel.RowItem(
          label: l10n.format(.harnessAdapterActionUpdate, latest.description),
          chevron: false, enabled: canMutate, detail: detail))
    case (.installed, .upToDate):
      kinds.append(.install)
      items.append(
        PaletteModel.RowItem(
          label: l10n.format(.harnessAdapterActionReinstall, entry.version.description),
          chevron: false, enabled: canMutate, detail: l10n.string(.harnessAdapterBadgeUpToDate)))
    case (.installed, .aheadOfRegistry), (.installed, nil), (.corrupt, _):
      break
    }
  }

  static func appendEditCustomCommandRow(
    _ input: DetailInput,
    kinds: inout [DetailRowKind],
    items: inout [PaletteModel.RowItem]
  ) {
    let l10n = input.l10n
    let key = SettingKeys.harnessAdapterCommand(for: input.kind)
    let wsCmd = input.workspaceOverrides[key]
    let globalCmd = input.globalSettings[key]
    let detail: String
    if let wsCmd {
      detail = l10n.format(
        .harnessAdapterCmdDetailScoped,
        HarnessAdapterPresentation.shortCommand(wsCmd),
        l10n.string(.settingsScopeWorkspace))
    } else if let globalCmd {
      detail = l10n.format(
        .harnessAdapterCmdDetailScoped,
        HarnessAdapterPresentation.shortCommand(globalCmd),
        l10n.string(.settingsScopeGlobal))
    } else {
      detail = l10n.string(.harnessAdapterCmdDetailUnset)
    }
    kinds.append(.editCustomCommand)
    items.append(
      PaletteModel.RowItem(
        label: l10n.string(.harnessAdapterActionEditCmd),
        chevron: true, detail: detail))
  }
}
