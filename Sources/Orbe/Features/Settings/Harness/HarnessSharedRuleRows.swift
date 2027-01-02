import SwiftUI

enum HarnessSharedRuleRows {
  enum RowKind: Equatable {
    case errorBanner(String)
    case configUnavailable(String)
    case repositoryUnresolved
    case fileSection(HarnessSharedInstructionFile)
    case fileStatus(HarnessSharedInstructionFile)
    case cliPolicy(file: HarnessSharedInstructionFile, agent: HarnessAgentKind)
  }

  struct BuildResult {
    let kinds: [RowKind]
    let items: [PaletteModel.RowItem]
  }

  private struct PolicyRowContext {
    let scopeTab: HarnessSharedRulesSubpaletteController.ScopeTab
    let canEdit: Bool
    let target: HarnessRepositoryTarget?
    let l10n: LocalizationStore
  }

  static func buildOverview(
    snapshot: HarnessSharedInstructionsSnapshot,
    configSnapshot: HarnessConfigSnapshot,
    scopeTab: HarnessSharedRulesSubpaletteController.ScopeTab,
    overviewError: String?,
    l10n: LocalizationStore
  ) -> BuildResult {
    var kinds: [RowKind] = []
    var items: [PaletteModel.RowItem] = []

    if let overviewError {
      kinds.append(.errorBanner(overviewError))
      items.append(PaletteModel.RowItem(label: overviewError, enabled: false, failure: true))
    }
    if !snapshot.isConfigAvailable {
      let message = l10n.string(.settingsHarnessDbUnavailable)
      kinds.append(.configUnavailable(message))
      items.append(PaletteModel.RowItem(label: message, enabled: false, failure: true))
    }
    if scopeTab == .repository && snapshot.repositoryTarget == nil {
      let message = l10n.string(.settingsHarnessSharedTargetUnresolved)
      kinds.append(.repositoryUnresolved)
      items.append(PaletteModel.RowItem(label: message, enabled: false, failure: true))
    }

    let canEdit =
      snapshot.isConfigAvailable && (scopeTab == .global || snapshot.repositoryTarget != nil)
    let policyContext = PolicyRowContext(
      scopeTab: scopeTab,
      canEdit: canEdit,
      target: snapshot.repositoryTarget,
      l10n: l10n)

    for entry in snapshot.entries {
      kinds.append(.fileSection(entry.file))
      items.append(
        PaletteModel.RowItem(
          label: entry.file.rawValue, chevron: false, enabled: false, sectionHeader: true))

      let trustedDigest = snapshot.repositoryTarget.flatMap {
        configSnapshot.trustedSharedInstructionDigest(scope: $0.scope, file: entry.file)
      }
      kinds.append(.fileStatus(entry.file))
      items.append(
        makeFileStatusRow(
          entry: entry, isConfigAvailable: snapshot.isConfigAvailable,
          trustedDigest: trustedDigest, l10n: l10n))

      for agent in HarnessAgentKind.allCases {
        kinds.append(.cliPolicy(file: entry.file, agent: agent))
        items.append(makeCLIPolicyRow(entry: entry, agent: agent, policyContext: policyContext))
      }
    }

    return BuildResult(kinds: kinds, items: items)
  }

  static func modeLabel(
    _ mode: HarnessSharedInstructionMode, l10n: LocalizationStore
  ) -> String {
    switch mode {
    case .cliNative: l10n.string(.settingsHarnessSharedModeCliNative)
    case .orbeAppend: l10n.string(.settingsHarnessSharedModeOrbeAppend)
    }
  }

  private static func makeFileStatusRow(
    entry: HarnessSharedInstructionEntry,
    isConfigAvailable: Bool,
    trustedDigest: String?,
    l10n: LocalizationStore
  ) -> PaletteModel.RowItem {
    guard isConfigAvailable else {
      return PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessSharedStatusDbUnavailable), enabled: false)
    }
    switch entry.status {
    case .loaded(_, let digest, .trusted, _):
      return PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessSharedStatusTrusted),
        chevron: true,
        leading: AnyView(MarkGlyph(kind: .success, width: 11, color: Color.theme.success)),
        detail: shortDigest(digest))
    case .loaded(_, let digest, .untrusted, let reason):
      let labelKey: L10nKey =
        reason == .digestChanged
        ? .settingsHarnessSharedStatusDigestChanged
        : .settingsHarnessSharedStatusUntrusted
      return PaletteModel.RowItem(
        label: l10n.string(labelKey),
        chevron: true,
        leading: AnyView(MarkGlyph(kind: .warning, width: 11, color: Color.theme.stateWaiting)),
        detail: shortDigest(digest))
    case .invalid(let diagnostic):
      if trustedDigest != nil {
        return PaletteModel.RowItem(
          label: diagnostic.message,
          chevron: true,
          leading: AnyView(MarkGlyph(kind: .errorCircle, width: 11, color: Color.theme.danger)))
      }
      return PaletteModel.RowItem(label: diagnostic.message, enabled: false, failure: true)
    case .absent:
      if trustedDigest != nil {
        return PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessSharedAbsentTrust), chevron: true)
      }
      return PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessSharedStatusAbsent), enabled: false)
    case .skippedCliNative:
      if trustedDigest != nil {
        return PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessSharedCliNativeTrust), chevron: true)
      }
      return PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessSharedStatusCliNative), enabled: false)
    case .repositoryUnresolved:
      return PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessSharedStatusUnresolved), enabled: false)
    }
  }

  private static func makeCLIPolicyRow(
    entry: HarnessSharedInstructionEntry,
    agent: HarnessAgentKind,
    policyContext: PolicyRowContext
  ) -> PaletteModel.RowItem {
    let resolved = entry.policies[agent] ?? .defaultPolicy
    let l10n = policyContext.l10n
    switch policyContext.scopeTab {
    case .global:
      let globalMode = resolved.globalMode ?? .cliNative
      let overrideNote: String? = resolved.repositoryOverride.map { overrideMode in
        let noteKey: L10nKey =
          policyContext.target?.scope.kind == .directory
          ? .settingsHarnessSharedFolderOverrideNote
          : .settingsHarnessSharedRepoOverrideNote
        return l10n.format(noteKey, modeLabel(overrideMode, l10n: l10n))
      }
      return PaletteModel.RowItem(
        label: "\(agent.rawValue)  \(modeLabel(globalMode, l10n: l10n))",
        chevron: false,
        enabled: policyContext.canEdit,
        detail: overrideNote)
    case .repository:
      let isOverridden = resolved.repositoryOverride != nil
      return PaletteModel.RowItem(
        label: "\(agent.rawValue)  \(modeLabel(resolved.mode, l10n: l10n))",
        chevron: false,
        enabled: policyContext.canEdit,
        inherited: !isOverridden,
        detail: isOverridden ? nil : l10n.string(.settingsInheritedNote))
    }
  }

  private static func shortDigest(_ digest: String) -> String {
    "sha256: \(digest.prefix(12))…"
  }

  static func buildScopeSegments(
    snapshot: HarnessSharedInstructionsSnapshot,
    scopeTab: HarnessSharedRulesSubpaletteController.ScopeTab,
    l10n: LocalizationStore
  ) -> [PaletteModel.Segment] {
    let hasGlobalAppend = snapshot.entries.contains { entry in
      entry.policies.values.contains { $0.globalMode == .orbeAppend }
    }
    let hasRepoOverride = snapshot.entries.contains { entry in
      entry.policies.values.contains { $0.repositoryOverride != nil }
    }
    let repoLabelKey: L10nKey =
      snapshot.repositoryTarget?.scope.kind == .directory
      ? .settingsHarnessSharedTabFolder
      : .settingsHarnessSharedTabRepository
    return [
      PaletteModel.Segment(
        id: HarnessSharedRulesSubpaletteController.ScopeTab.global,
        label: l10n.string(.settingsHarnessSharedTabGlobal),
        indicator: hasGlobalAppend ? .saved : .none,
        active: scopeTab == .global),
      PaletteModel.Segment(
        id: HarnessSharedRulesSubpaletteController.ScopeTab.repository,
        label: l10n.string(repoLabelKey),
        indicator: hasRepoOverride ? .saved : .none,
        active: scopeTab == .repository),
    ]
  }
}
