import Foundation

/// `Agent` の新規起動で起動先を決める材料。
struct HarnessAgentLaunchRequest: Equatable, Sendable {
  let explicitKind: HarnessAgentKind?
  let explicitModel: String?
  /// 役割ありなら役割の実効優先順（役割専用、無ければ全体）、役割なしなら全体の優先順。
  let effectiveChain: [HarnessFallbackCandidate]
  /// 役割専用に設定された優先順（役割なし・未設定・WS の空上書きは空）。
  let roleSpecificChain: [HarnessFallbackCandidate]
  let callerKind: HarnessAgentKind
  let callerModel: String?
  /// `explicitKind` の直近の手動選択モデル。
  let lastManualModel: String?
  /// `nil` は判定材料が無く、利用枠とアダプタの可否を評価しない。
  let policy: HarnessFallbackPolicyContext?
}

/// `Agent` の新規起動で決まった起動先。
struct HarnessAgentLaunchTarget: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let initialModelMode: HarnessACPInitialModelMode
  /// 優先順または明示指定で決まった（`false` は呼び出し元の継承）。
  let assigned: Bool
  /// 明示指定の CLI・モデルで起動する（枠切れでも自動で引き継がず、失敗として親へ返す）。
  let autoFallbackDisabled: Bool
}

/// `Agent` の新規起動の解決結果。
enum HarnessAgentLaunchResolution: Equatable, Sendable {
  case launch(HarnessAgentLaunchTarget)
  /// 明示モデルを照合する候補が未取得のため、候補を取得してから解決し直す。
  case needsModelProbe(kind: HarnessAgentKind)
  /// `cli`・`model` を省略し、優先順の全候補が使えない。
  case allFallbackCandidatesUnavailable(HarnessChainResolution)
  case explicitModelInvalid(kind: HarnessAgentKind, requested: String, availableModels: [String])
  /// 明示モデルを照合する候補を取得できなかった。
  case explicitModelOptionsUnavailable(kind: HarnessAgentKind, requested: String)
  /// 明示指定の起動先がアダプタ不可・温存・利用枠不足で使えない。
  case explicitTargetUnavailable(HarnessCandidateEvaluation)
}

extension HarnessFallbackResolver {
  /// `cli`・`model` を省略した起動は優先順から 2 パスで選び（空なら呼び出し元を継承）、明示指定の起動は 1 つの
  /// 起動先だけを評価して、使えなければ別の候補へ切り替えずに失敗を返す。
  /// - `cli` のみ: 優先順にある同じ CLI の先頭のモデル → その CLI の直近の手動選択モデル → CLI の既定モデル。
  /// - `model` のみ: 役割専用の優先順の先頭の CLI、無ければ呼び出し元の CLI。
  /// - `modelOptions` は対象 CLI のモデル候補（未取得は空）。`didProbeModelOptions` は候補の取得を済ませたか。
  static func resolveAgentLaunch(
    _ request: HarnessAgentLaunchRequest,
    modelOptions: (HarnessAgentKind) -> [String],
    didProbeModelOptions: Bool
  ) -> HarnessAgentLaunchResolution {
    let kind: HarnessAgentKind
    let model: String?
    let mode: HarnessACPInitialModelMode
    switch (request.explicitKind, request.explicitModel) {
    case (nil, nil):
      return resolveFromPriority(request)
    case (let explicitKind, let explicitModel?):
      kind = explicitKind ?? request.roleSpecificChain.first?.kind ?? request.callerKind
      model = explicitModel
      mode = .required
    case (let explicitKind?, nil):
      kind = explicitKind
      if let ranked = request.effectiveChain.first(where: { $0.kind == explicitKind }) {
        model = ranked.model
        mode = .required
      } else {
        model = request.lastManualModel
        mode = .fallbackToCurrent
      }
    }
    let evaluation = request.policy.map {
      HarnessFallbackEvaluator.evaluate(kind: kind, model: model, policy: $0)
    }
    if let evaluation, !evaluation.isAdapterAvailable {
      return .explicitTargetUnavailable(evaluation)
    }
    if let explicitModel = request.explicitModel {
      let options = modelOptions(kind)
      guard HarnessCatalogIdentifier.isValidModelName(explicitModel) else {
        return .explicitModelInvalid(
          kind: kind, requested: explicitModel, availableModels: options)
      }
      if options.isEmpty {
        return didProbeModelOptions
          ? .explicitModelOptionsUnavailable(kind: kind, requested: explicitModel)
          : .needsModelProbe(kind: kind)
      }
      guard options.contains(explicitModel) else {
        return .explicitModelInvalid(
          kind: kind, requested: explicitModel, availableModels: options)
      }
    }
    if let evaluation, !evaluation.isLaunchable {
      return .explicitTargetUnavailable(evaluation)
    }
    return .launch(
      HarnessAgentLaunchTarget(
        kind: kind, model: model, initialModelMode: mode, assigned: true,
        autoFallbackDisabled: true))
  }

  private static func resolveFromPriority(
    _ request: HarnessAgentLaunchRequest
  ) -> HarnessAgentLaunchResolution {
    guard !request.effectiveChain.isEmpty, let policy = request.policy else {
      return .launch(
        HarnessAgentLaunchTarget(
          kind: request.callerKind, model: request.callerModel,
          initialModelMode: .fallbackToCurrent, assigned: false, autoFallbackDisabled: false))
    }
    let resolution = HarnessFallbackEvaluator.resolve(chain: request.effectiveChain, policy: policy)
    guard let selected = resolution.selected else {
      return .allFallbackCandidatesUnavailable(resolution)
    }
    return .launch(
      HarnessAgentLaunchTarget(
        kind: selected.kind, model: selected.model, initialModelMode: .required, assigned: true,
        autoFallbackDisabled: false))
  }
}
