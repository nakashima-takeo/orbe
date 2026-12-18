import Foundation

@testable import Orbe

/// 状態と確定結果を差し替えられるモデルポップオーバーの接続口。
@MainActor
final class HarnessModelTargetStub {
  var state: HarnessModelTargetState?
  var catalog: HarnessModelCatalogSnapshot
  var options: [HarnessAgentKind: HarnessModelCatalogResolvedOptions]
  var isDraft = false
  /// 確定ごとに先頭から取り出す結果（空なら切替成功）。
  var results: [HarnessModelTargetResult] = []
  private(set) var applied: [HarnessModelTargetSelection] = []
  private(set) var openedSettings: [HarnessAgentKind] = []
  private(set) var fetched: [(kind: HarnessAgentKind, force: Bool)] = []

  init(
    state: HarnessModelTargetState = DesignSceneFixtures.harnessModelTargetState(),
    catalog: HarnessModelCatalogSnapshot = DesignSceneFixtures.harnessPreviewCatalog()
  ) {
    self.state = state
    self.catalog = catalog
    self.options = Dictionary(
      uniqueKeysWithValues: catalog.entries.map { ($0.kind, $0.resolvedOptions) })
  }

  /// ライブは非同期・ドラフトは同期で確定する（本番の接続口と同じ）。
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
      fetchModels: { [self] kind, force in fetched.append((kind, force)) },
      usageStore: nil,
      modelProbeStore: nil,
      previewNow: nil,
      isDraft: isDraft
    )
  }

  /// `catalog` の各 CLI の候補を `options` で差し替えたカタログ（追従時の I/O なし再構築に相当）。
  private func currentCatalog() -> HarnessModelCatalogSnapshot {
    HarnessModelCatalogSnapshot(
      entries: catalog.entries.map {
        HarnessModelCatalogEntry(
          kind: $0.kind, adapterStatus: $0.adapterStatus,
          resolvedOptions: options[$0.kind] ?? $0.resolvedOptions,
          defaultModel: $0.defaultModel, isDefaultAgent: $0.isDefaultAgent,
          isCurrentRoot: $0.isCurrentRoot)
      },
      configuredDefaultAgent: catalog.configuredDefaultAgent,
      resolvedDefaultAgent: catalog.resolvedDefaultAgent)
  }

  func makePalette(language: Language = .ja) -> HarnessModelPaletteModel {
    HarnessModelPaletteModel(
      workspaceId: UUID(), tabId: 1, target: target,
      localization: LocalizationStore(language: language))!
  }
}

/// 状態と確定結果を差し替えられる承認ポリシーポップオーバーの接続口。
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
