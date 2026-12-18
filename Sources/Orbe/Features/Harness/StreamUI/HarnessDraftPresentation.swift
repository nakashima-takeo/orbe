import Foundation

/// 0 ターン目ドラフトの表示用写像（`.fresh` の構成と環境から導出）。
struct HarnessDraftPresentation: Equatable, Sendable {
  let kind: HarnessAgentKind?
  let effectiveModel: String?
  let modelIsExplicit: Bool
  let approvalPolicy: HarnessApprovalPolicy
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]
  /// 選択中 CLI（未選択時は全 CLI）の診断結果。
  let selectedAdapterProblem: HarnessAdapterError?

  init(draft: HarnessDraftConfig, environment: HarnessDraftEnvironment) {
    kind = draft.kind
    effectiveModel = draft.effectiveModel(defaultModels: environment.defaultModels)
    modelIsExplicit = draft.modelIsExplicit
    approvalPolicy = draft.approvalPolicy
    adapterStatuses = environment.adapterStatuses
    selectedAdapterProblem = Self.adapterProblem(
      kind: draft.kind, statuses: environment.adapterStatuses)
  }

  /// 選択中 CLI の診断結果。未選択（利用できる CLI が無い）なら既定 CLI の解決失敗と同じ代表エラーを返す。
  static func adapterProblem(
    kind: HarnessAgentKind?,
    statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAdapterError? {
    if let kind { return statuses[kind]?.resolutionError }
    return HarnessAdapterResolver.representativeError(from: statuses)
  }
}
