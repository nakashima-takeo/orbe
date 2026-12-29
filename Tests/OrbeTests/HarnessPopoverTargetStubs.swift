import Foundation

@testable import Orbe

@MainActor
final class HarnessModelTargetStub {
  var state: HarnessModelTargetState?
  var catalog: HarnessModelCatalogSnapshot
  var options: [HarnessAgentKind: HarnessModelCatalogResolvedOptions]
  var isDraft = false
  var results: [HarnessModelTargetResult] = []
  private(set) var applied: [HarnessModelTargetSelection] = []
  private(set) var openedSettings: [HarnessAgentKind] = []

  init(
    state: HarnessModelTargetState = DesignSceneFixtures.harnessModelTargetState(),
    catalog: HarnessModelCatalogSnapshot = DesignSceneFixtures.harnessPreviewCatalog()
  ) {
    self.state = state
    self.catalog = catalog
    self.options = Dictionary(
      uniqueKeysWithValues: catalog.entries.map { ($0.kind, $0.resolvedOptions) })
  }

  var target: HarnessModelPaletteTarget {
    let apply: (HarnessModelTargetSelection) -> HarnessModelTargetResult = { [self] selection in
      applied.append(selection)
      return results.isEmpty
        ? .switched(kind: selection.kind, model: nil) : results.removeFirst()
    }
    return HarnessModelPaletteTarget(
      readState: { [self] in state },
      initialCatalog: currentCatalog(),
      refreshCatalog: { [self] in currentCatalog() },
      applySelection: isDraft ? .sync(apply) : .async { apply($0) },
      openAdapterSettings: { [self] in openedSettings.append($0) },
      usageStore: nil,
      modelProbeStore: nil,
      previewNow: nil,
      isDraft: isDraft
    )
  }

  private func currentCatalog() -> HarnessModelCatalogSnapshot {
    HarnessModelCatalogSnapshot(
      entries: catalog.entries.map {
        HarnessModelCatalogEntry(
          kind: $0.kind, adapterStatus: $0.adapterStatus,
          resolvedOptions: options[$0.kind] ?? $0.resolvedOptions,
          isCurrentRoot: $0.isCurrentRoot)
      })
  }

  func makePalette(language: Language = .ja) -> HarnessModelPaletteModel {
    HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1, target: target,
      localization: LocalizationStore(language: language))!
  }
}

@MainActor
final class HarnessApprovalPolicyTargetStub {
  var state: HarnessApprovalPolicyTargetState?
  var results: [HarnessSetApprovalPolicyResult] = []
  private(set) var applied: [HarnessApprovalPolicy] = []

  init(
    currentPolicy: HarnessApprovalPolicy = .auto,
    blocker: HarnessApprovalPolicySwitchBlocker? = nil,
    hasRunningNextTurnApprovalSession: Bool = false
  ) {
    state = HarnessApprovalPolicyTargetState(
      kind: .claude, currentPolicy: currentPolicy, blocker: blocker,
      hasRunningNextTurnApprovalSession: hasRunningNextTurnApprovalSession)
  }

  func setBlocker(_ blocker: HarnessApprovalPolicySwitchBlocker?) {
    guard let state else { return }
    self.state = HarnessApprovalPolicyTargetState(
      kind: state.kind, currentPolicy: state.currentPolicy, blocker: blocker,
      hasRunningNextTurnApprovalSession: state.hasRunningNextTurnApprovalSession)
  }

  var target: HarnessApprovalPolicyPaletteTarget {
    HarnessApprovalPolicyPaletteTarget(
      readState: { [self] in state },
      applyPolicy: .async { [self] policy in
        applied.append(policy)
        return results.isEmpty ? .switched(policy) : results.removeFirst()
      }
    )
  }

  func makePalette() -> HarnessApprovalPolicyPaletteModel {
    HarnessApprovalPolicyPaletteModel(
      workspaceId: UUID(), tabId: 1, target: target,
      localization: LocalizationStore(language: .ja))!
  }
}
