import SwiftUI

/// ACP アダプタ CLI 詳細面の内訳・手動案内行とカスタムコマンド編集の chrome 構築補助。
@MainActor
extension HarnessAdapterRows {
  static func buildCommandEditorSegments(
    editor: HarnessAdapterCommandEditorModel,
    l10n: LocalizationStore
  ) -> [PaletteModel.Segment] {
    HarnessAdapterCommandEditorModel.scopes.map { scope in
      let indicator: PaletteModel.SegmentIndicator =
        switch editor.indicator(for: scope) {
        case .none: .none
        case .saved: .saved
        case .dirty: .dirty
        }
      let labelKey: L10nKey =
        scope == .global ? .settingsScopeGlobal : .settingsScopeWorkspace
      return PaletteModel.Segment(
        label: l10n.string(labelKey), indicator: indicator, active: scope == editor.activeScope)
    }
  }

  static func buildCommandEditorHeaderPills(
    editor: HarnessAdapterCommandEditorModel,
    l10n: LocalizationStore
  ) -> [PaletteModel.HeaderPill] {
    switch editor.activeScope {
    case .global:
      return [PaletteModel.HeaderPill(label: l10n.string(.settingsScopeGlobal))]
    case .workspace:
      let overridden = editor.hasSavedValue(for: .workspace)
      return [
        PaletteModel.HeaderPill(
          label: l10n.string(
            overridden ? .settingsAgentCmdScopeOverride : .settingsScopeWorkspace),
          accent: overridden)
      ]
    }
  }

  static func sectionHeaderLabel(_ key: L10nKey, l10n: LocalizationStore) -> String {
    let text = l10n.string(key)
    return l10n.language == .en ? text.uppercased() : text
  }

  static func buildDetailInfo(
    _ input: DetailInput,
    manualGuide: HarnessAdapterPresentation.ManualGuide
  ) -> DetailInfoModel {
    let l10n = input.l10n
    let items: [BreakdownItem] = [
      .init(label: l10n.string(.harnessAdapterRowCustom), value: customBreakdownText(input)),
      .init(label: l10n.string(.harnessAdapterRowManaged), value: managedBreakdownText(input)),
      .init(label: l10n.string(.harnessAdapterRowPath), value: pathBreakdownText(input)),
      .init(label: l10n.string(.harnessAdapterRowRegistry), value: registryBreakdownText(input)),
    ]
    var breakdownNotes: [String] = []
    if case .aheadOfRegistry = input.status.updateState {
      breakdownNotes.append(l10n.string(.harnessAdapterBreakdownAheadNote))
    }
    if case .installed(let manifest) = input.status.managedState,
      case .updateAvailable(_, let latest) = input.status.updateState,
      case .binary = manifest.distribution,
      let entry = input.coordinator.registrySnapshot?.entry(for: input.kind),
      case .npx = entry.distribution
    {
      breakdownNotes.append(
        l10n.format(
          .harnessAdapterUpdateDistSwitch, manifest.version.description, latest.description))
    }
    return DetailInfoModel(
      breakdownTitle: l10n.string(.harnessAdapterSectionBreakdown),
      breakdownItems: items,
      breakdownNotes: breakdownNotes,
      manualTitle: l10n.string(.harnessAdapterSectionManual),
      manualNotes: manualGuide.notes)
  }

  static func distributionDetail(
    entry: HarnessRegistryEntry,
    toolchain: HarnessNodeToolchain,
    l10n: LocalizationStore
  ) -> String {
    let label = HarnessAdapterPresentation.distributionLabel(entry.distribution)
    if case .npx = entry.distribution, !toolchain.missingForNPXInstall.isEmpty {
      let missing = toolchain.missingForNPXInstall.joined(separator: ", ")
      return l10n.format(.harnessAdapterDistMissingTools, label, missing)
    }
    return label
  }

  private static func customBreakdownText(_ input: DetailInput) -> String {
    let l10n = input.l10n
    let key = SettingKeys.harnessAdapterCommand(for: input.kind)
    if let wsCmd = input.workspaceOverrides[key] {
      return l10n.format(
        .harnessAdapterCmdDetailScoped,
        HarnessAdapterPresentation.shortCommand(wsCmd),
        l10n.string(.harnessAdapterScopeWsOverrideTag))
    }
    if let globalCmd = input.globalSettings[key] {
      return l10n.format(
        .harnessAdapterCmdDetailScoped,
        HarnessAdapterPresentation.shortCommand(globalCmd),
        l10n.string(.settingsScopeGlobal))
    }
    return l10n.string(.harnessAdapterBreakdownUnset)
  }

  private static func managedBreakdownText(_ input: DetailInput) -> String {
    let l10n = input.l10n
    switch input.status.managedState {
    case .notInstalled:
      return l10n.string(.harnessAdapterBreakdownMissing)
    case .corrupt:
      return l10n.string(.harnessAdapterBreakdownCorrupt)
    case .installed(let manifest):
      let dist = HarnessAdapterPresentation.distributionLabel(manifest.distribution)
      var parts = ["v\(manifest.version.description) (\(dist))"]
      if case .npx(let npx) = manifest.distribution, npx.runtime == .node,
        input.status.nodeToolchain.node == nil
      {
        parts.append(l10n.string(.harnessAdapterBreakdownNodeWarn))
      }
      if input.coordinator.isKindInUse(input.kind) {
        parts.append(l10n.string(.harnessAdapterBreakdownInUse))
      }
      return parts.joined(separator: " · ")
    }
  }

  private static func pathBreakdownText(_ input: DetailInput) -> String {
    guard let path = input.status.detectedPath else {
      return input.l10n.string(.harnessAdapterBreakdownNotFound)
    }
    return HarnessAdapterPresentation.formattedPath(path, kind: input.kind)
  }

  private static func registryBreakdownText(_ input: DetailInput) -> String {
    let l10n = input.l10n
    guard let snapshot = input.coordinator.registrySnapshot else {
      return input.coordinator.registryError != nil
        ? l10n.string(.harnessAdapterRegSummaryError)
        : l10n.string(.harnessAdapterBreakdownUnchecked)
    }
    guard case .success(let entry) = snapshot.result(for: input.kind) else {
      return l10n.string(.harnessAdapterRegSummaryError)
    }
    let stateKey: L10nKey =
      switch input.status.updateState {
      case .updateAvailable: .harnessAdapterRegStateUpdate
      case .upToDate: .harnessAdapterRegStateUpToDate
      case .aheadOfRegistry: .harnessAdapterRegStateAhead
      case nil: .harnessAdapterRegStateAvailable
      }
    let base = l10n.format(
      .harnessAdapterRegDetail,
      entry.version.description,
      l10n.string(stateKey),
      HarnessAdapterPresentation.distributionLabel(entry.distribution))
    guard input.coordinator.registryError != nil else { return base }
    return "\(base) · \(l10n.string(.harnessAdapterRegCachedRecheckFail))"
  }
}
