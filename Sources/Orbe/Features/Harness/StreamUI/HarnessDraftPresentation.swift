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

  /// `HarnessAdapterResolver.resolveDefaultKind(from:settings:)` と同じ優先順で診断結果を選ぶ。
  static func adapterProblem(
    kind: HarnessAgentKind?,
    statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAdapterError? {
    if let kind { return statuses[kind]?.resolutionError }
    let setupError = HarnessAgentKind.allCases.lazy
      .compactMap { statuses[$0]?.resolutionError }
      .first { !$0.isMissingAdapter }
    return setupError ?? .noAdapterInstalled
  }
}
