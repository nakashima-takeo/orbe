import Foundation

/// 1 回の判定に使う材料（実効の切替条件・温存・3 CLI の利用枠とアダプタ診断・時刻）。
struct HarnessFallbackPolicyContext: Equatable, Sendable {
  let threshold: HarnessFallbackThreshold
  let overagePolicy: HarnessOveragePolicy
  let reservedPools: Set<HarnessQuotaPoolKey>
  let quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  /// `nil` はアダプタの可否を判定に含めない（使用量・温存だけの表示判定）。
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]?
  let now: Date
}

/// 候補を利用できない理由（アダプタ可否 → 温存 → しきい値・従量課金枠の順に 1 つ）。
enum HarnessCandidateUnavailability: Equatable, Sendable {
  case adapterUnavailable(HarnessAdapterError)
  case reserved(poolIds: [String])
  case quotaReached(
    reachedPools: [HarnessQuotaPool],
    isHardLimit: Bool,
    recoveryAt: Date?,
    overageExhausted: Bool
  )
}

/// 役割あり子の起動で使う、呼び出し元 workspace の設定 DB のスナップショットと判定材料。
struct HarnessFallbackLaunchContext {
  let config: HarnessConfigSnapshot
  let workspaceId: UUID
  let policy: HarnessFallbackPolicyContext
}

/// 1 候補の評価。各軸の事実を早期リターンせずすべて持ち、そこから利用可否を導く。
struct HarnessCandidateEvaluation: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let isAdapterAvailable: Bool
  let adapterError: HarnessAdapterError?
  let applicablePools: [HarnessQuotaPool]
  let reservedPoolIds: [String]
  let reachedPools: [HarnessQuotaPool]
  let exhaustedPools: [HarnessQuotaPool]
  let runtimeOverageRejected: Bool
  /// 定額枠の上限へ到達済みで、従量課金枠を使って継続するときだけ真。
  let usingOverage: Bool
  let unavailability: HarnessCandidateUnavailability?

  var isUsable: Bool { unavailability == nil }
  var isReserved: Bool { !reservedPoolIds.isEmpty }
  var isThresholdReached: Bool { !reachedPools.isEmpty || runtimeOverageRejected }
  var isHardExhausted: Bool { !exhaustedPools.isEmpty || runtimeOverageRejected }
}

/// 優先順リスト全体の評価と、先頭から見た最初の利用可能候補。
struct HarnessChainResolution: Equatable, Sendable {
  let chain: [HarnessFallbackCandidate]
  let evaluations: [HarnessCandidateEvaluation]
  let selectedIndex: Int?

  var selected: HarnessFallbackCandidate? { selectedIndex.map { chain[$0] } }

  /// しきい値到達で使えない候補のうち、最も早く回復する時刻。
  var earliestRecoveryAt: Date? {
    evaluations.compactMap { evaluation -> Date? in
      if case .quotaReached(_, _, let recoveryAt?, _) = evaluation.unavailability {
        return recoveryAt
      }
      return nil
    }.min()
  }

  var hasQuotaReachedCandidate: Bool {
    evaluations.contains { evaluation in
      if case .quotaReached = evaluation.unavailability { return true }
      return false
    }
  }

  /// 全候補がアダプタの未導入・設定エラーだけで使えない。
  var hasAdapterProblemOnly: Bool {
    guard selectedIndex == nil, !evaluations.isEmpty else { return false }
    return evaluations.allSatisfy { evaluation in
      if case .adapterUnavailable = evaluation.unavailability { return true }
      return false
    }
  }
}

/// 利用枠・退避しきい値・温存・従量課金枠方針・アダプタ可否を一貫評価する単一の純関数群。起動時解決・優先順リスト・
/// Usage・フッター帯・`⌘M`・`ListModels` が同じ結果を使う。
enum HarnessFallbackEvaluator {
  static func evaluate(
    kind: HarnessAgentKind, model: String?, policy: HarnessFallbackPolicyContext
  ) -> HarnessCandidateEvaluation {
    let status = policy.adapterStatuses?[kind]
    let isAdapterAvailable = policy.adapterStatuses == nil || status?.isAvailable == true
    let adapterError = status?.resolutionError
    let quota = policy.quotasByKind[kind]
    let applicable = quota?.applicablePools(forModel: model, at: policy.now) ?? []
    let reservedPoolIds = HarnessQuotaPool.reservedPoolIdsForModel(
      kind: kind, model: model, applicablePools: applicable, reservedPools: policy.reservedPools)
    let reached = applicable.filter { $0.reaches(threshold: policy.threshold) }
    let exhausted = applicable.filter(\.isExhausted)
    let runtimeRejected =
      quota?.isRuntimeOverageRejectionActive(forModel: model, at: policy.now) == true
    let canUseOverage =
      !runtimeRejected && policy.overagePolicy == .afterPlan
      && quota?.overage?.availability == .available
    let usingOverage =
      isAdapterAvailable && reservedPoolIds.isEmpty && !exhausted.isEmpty && canUseOverage

    let unavailability: HarnessCandidateUnavailability?
    if !isAdapterAvailable {
      unavailability = .adapterUnavailable(adapterError ?? .adapterNotInstalled(kind))
    } else if !reservedPoolIds.isEmpty {
      unavailability = .reserved(poolIds: reservedPoolIds)
    } else if (!reached.isEmpty || runtimeRejected) && !canUseOverage {
      unavailability = .quotaReached(
        reachedPools: reached,
        isHardLimit: !exhausted.isEmpty || runtimeRejected,
        recoveryAt: recoveryAt(
          reached: reached, applicable: applicable, quota: quota, threshold: policy.threshold,
          now: policy.now),
        overageExhausted: runtimeRejected || quota?.overage?.availability == .exhausted)
    } else {
      unavailability = nil
    }
    return HarnessCandidateEvaluation(
      kind: kind, model: model, isAdapterAvailable: isAdapterAvailable,
      adapterError: adapterError, applicablePools: applicable, reservedPoolIds: reservedPoolIds,
      reachedPools: reached, exhaustedPools: exhausted, runtimeOverageRejected: runtimeRejected,
      usingOverage: usingOverage, unavailability: unavailability)
  }

  static func resolve(
    chain: [HarnessFallbackCandidate], policy: HarnessFallbackPolicyContext
  ) -> HarnessChainResolution {
    let evaluations = chain.map { evaluate(kind: $0.kind, model: $0.model, policy: policy) }
    return HarnessChainResolution(
      chain: chain, evaluations: evaluations,
      selectedIndex: evaluations.firstIndex(where: \.isUsable))
  }

  /// しきい値到達の枠があれば、その全ウィンドウの解除時刻の最大（1 つでも不明なら `nil`）。従量課金枠の
  /// 実行時拒否だけで止まっているなら、関係する枠の未来の解除時刻の最短。
  private static func recoveryAt(
    reached: [HarnessQuotaPool],
    applicable: [HarnessQuotaPool],
    quota: HarnessCLIQuota?,
    threshold: HarnessFallbackThreshold,
    now: Date
  ) -> Date? {
    if !reached.isEmpty {
      let resets = reached.flatMap(\.windows).filter { $0.reaches(threshold: threshold) }
        .map(\.resetsAt)
      guard !resets.isEmpty, !resets.contains(where: { $0 == nil }) else { return nil }
      return resets.compactMap { $0 }.max()
    }
    let resets =
      applicable.flatMap(\.windows).compactMap(\.resetsAt)
      + (quota?.overage?.meters.compactMap(\.resetsAt) ?? [])
    return resets.filter { $0 > now }.min()
  }
}

/// 親の初回送信の解決結果。
enum HarnessRootLaunchResolution: Equatable, Sendable {
  case launch(
    kind: HarnessAgentKind, model: String?, initialModelMode: HarnessACPInitialModelMode,
    didFallback: Bool)
  /// 優先順が空で、選択中 CLI のアダプタが使えない。
  case adapterError(HarnessAdapterError)
  /// 優先順が 1 件以上あり、すべて使えない。
  case allCandidatesUnavailable(HarnessChainResolution)
}

/// 役割あり子エージェントの新規起動の解決結果。
enum HarnessChildLaunchResolution: Equatable, Sendable {
  case launch(
    kind: HarnessAgentKind, model: String?, initialModelMode: HarnessACPInitialModelMode,
    assigned: Bool)
  case allCandidatesUnavailable(HarnessChainResolution)
}

/// 起動時のフォールバック解決。
enum HarnessFallbackResolver {
  /// 選択中のモデルが使えればそのまま、使えなければ全体の優先順の先頭から最初の利用可能候補へフォールバックする。
  static func resolveRootLaunch(
    kind: HarnessAgentKind?,
    model: String?,
    chain: [HarnessFallbackCandidate],
    policy: HarnessFallbackPolicyContext
  ) -> HarnessRootLaunchResolution {
    let draftMode: HarnessACPInitialModelMode = model != nil ? .required : .fallbackToCurrent
    var draftEvaluation: HarnessCandidateEvaluation?
    if let kind {
      let evaluation = HarnessFallbackEvaluator.evaluate(kind: kind, model: model, policy: policy)
      if evaluation.isUsable {
        return .launch(kind: kind, model: model, initialModelMode: draftMode, didFallback: false)
      }
      draftEvaluation = evaluation
    }
    guard !chain.isEmpty else {
      if let kind, draftEvaluation?.isAdapterAvailable == true {
        return .launch(kind: kind, model: model, initialModelMode: draftMode, didFallback: false)
      }
      if let error = draftEvaluation?.adapterError {
        return .adapterError(error)
      }
      if let kind {
        return .adapterError(.adapterNotInstalled(kind))
      }
      return .adapterError(
        HarnessAdapterResolver.representativeError(from: policy.adapterStatuses ?? [:]))
    }
    let resolution = HarnessFallbackEvaluator.resolve(chain: chain, policy: policy)
    guard let selected = resolution.selected else { return .allCandidatesUnavailable(resolution) }
    return .launch(
      kind: selected.kind, model: selected.model, initialModelMode: .required, didFallback: true)
  }

  /// 優先順が空なら呼び出し元を継承し、非空なら先頭から最初の利用可能候補で起動する。
  static func resolveChildLaunch(
    chain: [HarnessFallbackCandidate],
    callerKind: HarnessAgentKind,
    callerModel: String?,
    policy: HarnessFallbackPolicyContext
  ) -> HarnessChildLaunchResolution {
    guard !chain.isEmpty else {
      return .launch(
        kind: callerKind, model: callerModel, initialModelMode: .fallbackToCurrent,
        assigned: false)
    }
    let resolution = HarnessFallbackEvaluator.resolve(chain: chain, policy: policy)
    guard let selected = resolution.selected else { return .allCandidatesUnavailable(resolution) }
    return .launch(
      kind: selected.kind, model: selected.model, initialModelMode: .required, assigned: true)
  }
}
