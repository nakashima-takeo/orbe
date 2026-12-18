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
  private(set) var catalogLoads = 0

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
    HarnessModelPaletteTarget(
      readState: { [self] in state },
      loadCatalog: { [self] in
        catalogLoads += 1
        return catalog
      },
      refreshOptions: { [self] in options },
      applySelection: { [self] selection in
        applied.append(selection)
        return results.isEmpty
          ? .switched(kind: selection.kind, model: nil) : results.removeFirst()
      },
      openAdapterSettings: { [self] in openedSettings.append($0) },
      usageStore: nil,
      previewNow: nil,
      isDraft: isDraft
    )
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
      applyPolicy: { [self] policy in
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
