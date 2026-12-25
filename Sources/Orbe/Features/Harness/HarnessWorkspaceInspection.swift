import Foundation

/// workspace 1 つ分の起動判定の材料（実効設定・ドラフト環境・実効の全体優先順・フォールバック判定の文脈）。
/// 新規タブの初期化・初回接続・中断・非同期失敗の確定・調停が同じ組み立てを共有する。
struct HarnessWorkspaceInspection {
  let settings: EffectiveSettings
  let environment: HarnessDraftEnvironment
  let config: HarnessConfigSnapshot
  let workspaceId: UUID?
  let policy: HarnessFallbackPolicyContext

  /// 3 CLI のアダプタを 1 回の `ShellPATH` で診断し、設定 DB と使用量の現在値と合わせて組み立てる。
  @MainActor
  static func make(
    settings: EffectiveSettings,
    workspaceId: UUID?,
    runtime: HarnessRuntime,
    path: String? = nil
  ) -> Self {
    let statuses = runtime.adapterResolver.inspectAll(settings: settings, path: path)
    return Self(
      settings: settings,
      environment: HarnessDraftEnvironment(adapterStatuses: statuses),
      config: runtime.configStore.snapshot(),
      workspaceId: workspaceId,
      policy: runtime.fallbackPolicyContext(settings: settings, adapterStatuses: statuses))
  }

  var approvalPolicy: HarnessApprovalPolicy { settings[SettingKeys.harnessApprovalPolicy] }

  /// 導入済みの先頭の CLI（全未導入なら `nil`）。
  var firstAvailableKind: HarnessAgentKind? {
    HarnessAdapterResolver.resolveFirstAvailableKind(from: environment.adapterStatuses)
  }

  /// この workspace の実効の全体優先順。
  var rootChain: [HarnessFallbackCandidate] {
    config.resolveGlobalFallbackPriority(workspaceId: workspaceId).effective
  }

  /// 新規タブの初期選択。直近の手動選択、全体優先順の先頭の利用可能候補、導入済みの先頭の CLI の順に決める。
  func makeInitialDraft() -> HarnessDraftConfig {
    if let last = config.lastManualSelection() {
      return HarnessDraftConfig(kind: last.kind, model: last.model, approvalPolicy: approvalPolicy)
    }
    if let selected = HarnessFallbackEvaluator.resolve(chain: rootChain, policy: policy).selected {
      return HarnessDraftConfig(
        kind: selected.kind, model: selected.model, approvalPolicy: approvalPolicy)
    }
    return HarnessDraftConfig(kind: firstAvailableKind, approvalPolicy: approvalPolicy)
  }

  /// 親の初回送信の起動先。
  func resolveRootLaunch(for draft: HarnessDraftConfig) -> HarnessRootLaunchResolution {
    HarnessFallbackResolver.resolveRootLaunch(
      kind: draft.kind, model: draft.model, chain: rootChain, policy: policy)
  }

  /// 未解決の CLI と未明示の承認ポリシーを最新へそろえたうえで、初回接続の失敗を判定し直す。
  func refreshFreshDraft(
    _ draft: inout HarnessDraftConfig,
    failure: HarnessConnectFailure?
  ) -> HarnessConnectFailure? {
    let kindChanged = draft.fillUnresolvedKind(firstAvailableKind)
    draft.applyImplicitApprovalPolicy(approvalPolicy)
    return resolveFreshFailure(
      updatedDraft: draft, currentFailure: failure, kindChanged: kindChanged)
  }

  /// 環境が変わったあとの初回接続失敗の判定。アダプタ起因の失敗は対象 CLI が利用可能になったときだけ解除し、
  /// 依然利用できなければ最新の診断へ差し替える。全候補不可は起動時解決をやり直し、起動できるようになれば解除する。
  /// それ以外の失敗は CLI を補ったときだけ解除する。
  func resolveFreshFailure(
    updatedDraft: HarnessDraftConfig,
    currentFailure: HarnessConnectFailure?,
    kindChanged: Bool
  ) -> HarnessConnectFailure? {
    guard let currentFailure else { return nil }
    switch currentFailure {
    case .adapterNotInstalled, .adapterSetupRequired:
      guard let kind = updatedDraft.kind else {
        return .from(HarnessAdapterResolver.representativeError(from: environment.adapterStatuses))
      }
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
