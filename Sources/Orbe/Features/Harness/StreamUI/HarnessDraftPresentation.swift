import Foundation

/// 0 ターン目ドラフトの表示用写像（`.fresh` の構成と環境から導出）。
struct HarnessDraftPresentation: Equatable, Sendable {
  let kind: HarnessAgentKind?
  /// 選択中のモデル（`nil` は CLI の既定モデル）。
  let model: String?
  /// 初回接続中に実際に起動している CLI とモデル（起動時解決でフォールバックしたときはドラフトの選択と異なる）。
  let connectingTarget: HarnessConnectTarget?
  let approvalPolicy: HarnessApprovalPolicy
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]
  /// 選択中 CLI（未選択時は全 CLI）の診断結果。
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

  /// 使用量の表示に使う CLI（初回接続中は実際の起動先、それ以外はドラフトの選択）。
  var activeKind: HarnessAgentKind? { connectingTarget?.kind ?? kind }

  /// 使用量の表示に使うモデル（初回接続中は実際の起動先、それ以外はドラフトの選択）。
  var activeModel: String? { connectingTarget.map(\.model) ?? model }

  /// 選択中 CLI の診断結果。未選択（利用できる CLI が無い）なら代表エラーを返す。
  static func adapterProblem(
    kind: HarnessAgentKind?,
    statuses: [HarnessAgentKind: HarnessAdapterStatus]
  ) -> HarnessAdapterError? {
    if let kind { return statuses[kind]?.resolutionError }
    return HarnessAdapterResolver.representativeError(from: statuses)
  }
}
