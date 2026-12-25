import Foundation

/// workspace 1 つ分の起動判定の材料（実効設定・ドラフト環境・実効の全体優先順・フォールバック判定の文脈）。
/// 新規タブの初期化・初回接続・中断・非同期失敗の確定・調停が同じ組み立てを共有する。
struct HarnessWorkspaceInspection {
  let settings: EffectiveSettings
  let environment: HarnessDraftEnvironment
  let config: HarnessConfigSnapshot
  let workspaceId: UUID?
  let policy: HarnessFallbackPolicyContext

  /// アダプタの診断を、設定 DB と使用量の現在値と合わせて組み立てる。
  @MainActor
  static func make(
    settings: EffectiveSettings,
    workspaceId: UUID?,
    runtime: HarnessRuntime,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> Self {
    Self(
      settings: settings,
      environment: HarnessDraftEnvironment(adapterStatuses: adapterStatuses),
      config: runtime.configStore.snapshot(),
      workspaceId: workspaceId,
      policy: runtime.fallbackPolicyContext(settings: settings, adapterStatuses: adapterStatuses))
  }

  var approvalPolicy: HarnessApprovalPolicy { settings[SettingKeys.harnessApprovalPolicy] }

  /// この workspace の実効の全体優先順。
  var rootChain: [HarnessFallbackCandidate] {
    config.resolveGlobalFallbackPriority(workspaceId: workspaceId).effective
  }

  /// 新規タブの初期選択。直近の手動選択、全体優先順の先頭の利用可能候補、使える先頭の CLI の順に決める。
  /// 直近の手動選択は、利用者が決めた選択として扱う。
  func makeInitialDraft() -> HarnessDraftConfig {
    if let last = config.lastManualSelection() {
      return HarnessDraftConfig(
        kind: last.kind, model: last.model, selectionIsFixed: true, approvalPolicy: approvalPolicy)
    }
    if let selected = HarnessFallbackEvaluator.resolve(chain: rootChain, policy: policy).selected {
      return HarnessDraftConfig(
        kind: selected.kind, model: selected.model, approvalPolicy: approvalPolicy)
    }
    return HarnessDraftConfig(
      kind: HarnessAdapterResolver.resolveFirstAvailableKind(from: environment.adapterStatuses),
      approvalPolicy: approvalPolicy)
  }

  /// 親の初回送信の起動先。
  func resolveRootLaunch(for draft: HarnessDraftConfig) -> HarnessRootLaunchResolution {
    HarnessFallbackResolver.resolveRootLaunch(
      kind: draft.kind, model: draft.model, chain: rootChain, policy: policy)
  }

  /// CLI の選択と未明示の承認ポリシーを最新へそろえたうえで、初回接続の失敗を判定し直す。自動で決めた初期値を
  /// 選び直すのは、使えるかどうかが変わったとき（`availabilityChanged`）だけ。それ以外は未解決の CLI だけを補う。
  func refreshFreshDraft(
    _ draft: inout HarnessDraftConfig,
    failure: HarnessConnectFailure?,
    availabilityChanged: Bool
  ) -> HarnessConnectFailure? {
    let initial = makeInitialDraft()
    let kindChanged =
      availabilityChanged
      ? draft.reselect(from: initial) : draft.fillUnresolvedKind(from: initial)
    draft.applyImplicitApprovalPolicy(approvalPolicy)
    return resolveFreshFailure(
      updatedDraft: draft, currentFailure: failure, kindChanged: kindChanged)
  }

  /// 環境が変わったあとの初回接続失敗の判定。アダプタ起因の失敗は、失敗した CLI が使えるようになったときだけ解除し、
  /// 依然使えなければ最新の診断へ差し替える。CLI なしで送信したときの失敗が指す CLI は、全 CLI から選んだ代表エラーの
  /// もので、送信先ではないため、CLI が補われたら（`kindChanged`）その CLI で判定する。全候補不可は起動時解決を
  /// やり直し、起動できるようになれば解除する。それ以外の失敗は CLI の選択が変わったときだけ解除する。
  func resolveFreshFailure(
    updatedDraft: HarnessDraftConfig,
    currentFailure: HarnessConnectFailure?,
    kindChanged: Bool
  ) -> HarnessConnectFailure? {
    guard let currentFailure else { return nil }
    switch currentFailure {
    case .adapterNotInstalled, .adapterSetupRequired:
      guard let selectedKind = updatedDraft.kind else {
        return .from(HarnessAdapterResolver.representativeError(from: environment.adapterStatuses))
      }
      let kind = kindChanged ? selectedKind : currentFailure.focusKind ?? selectedKind
      guard let status = environment.adapterStatuses[kind], !status.isAvailable else {
        return nil
      }
      return status.resolutionError.map(HarnessConnectFailure.from) ?? currentFailure
    case .allFallbackCandidatesUnavailable:
      switch resolveRootLaunch(for: updatedDraft) {
      case .launch: return nil
      case .adapterError(let error): return .from(error)
      case .allCandidatesUnavailable(let resolution):
        return .allFallbackCandidatesUnavailable(resolution)
      }
    case .folderMissing, .other:
      return kindChanged ? nil : currentFailure
    }
  }
}
