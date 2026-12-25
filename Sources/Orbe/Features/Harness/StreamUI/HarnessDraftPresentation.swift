import Foundation

struct HarnessDraftPresentation: Equatable, Sendable {
  let kind: HarnessAgentKind?
  let model: String?
  let connectingTarget: HarnessConnectTarget?
  let approvalPolicy: HarnessApprovalPolicy
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]
  let selectedAdapterProblem: HarnessAdapterError?

  init(
    draft: HarnessDraftConfig,
    environment: HarnessDraftEnvironment,
    connectingTarget: HarnessConnectTarget? = nil
  ) {
    kind = draft.kind
    model = draft.model
    self.connectingTarget = connectingTarget
    approvalPolicy = draft.approvalPolicy
    adapterStatuses = environment.adapterStatuses
    selectedAdapterProblem = Self.adapterProblem(
      kind: draft.kind, statuses: environment.adapterStatuses)
  }

  var activeKind: HarnessAgentKind? { connectingTarget?.kind ?? kind }

  var activeModel: String? { connectingTarget.map(\.model) ?? model }

  static func adapterProblem(
    kind: HarnessAgentKind?,
    statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAdapterError? {
    if let kind { return statuses[kind]?.resolutionError }
    return HarnessAdapterResolver.representativeError(from: statuses)
  }
}
