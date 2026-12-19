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

/// 候補を定額枠の範囲で利用できない理由（アダプタ可否 → 温存 → しきい値の順に 1 つ）。
enum HarnessCandidateUnavailability: Equatable, Sendable {
  case adapterUnavailable(HarnessAdapterError)
  case reserved(poolIds: [String])
  /// `limitingSlot` は回復を決める窓（従量課金枠の実行時拒否だけで止まっているなら `nil`）。
  case quotaReached(
    reachedPools: [HarnessQuotaPool],
    isHardLimit: Bool,
    limitingSlot: HarnessQuotaPool.Slot?,
    recoveryAt: Date?,
    overageExhausted: Bool
  )
}

/// しきい値へ到達した窓から見た回復。評価器・優先順の表示・`⌘M`・子起動の拒否文が同じ規則で使う。
struct HarnessQuotaThresholdRecovery: Equatable, Sendable {
  /// 回復を決める窓（解除が最も遅い到達窓。解除時刻が不明な窓を最も遅いとみなし、同順位は `7d` を優先）。
  let slot: HarnessQuotaPool.Slot
  let window: HarnessQuotaWindow
  /// 到達した全窓が解ける時刻（1 つでも不明なら `nil`）。
  var recoveryAt: Date? { window.resetsAt }

  /// 到達した窓が無ければ `nil`。
  init?(reachedIn pools: [HarnessQuotaPool], threshold: HarnessFallbackThreshold) {
    let reached = pools.flatMap { pool in
      [(HarnessQuotaPool.Slot.fiveHour, pool.fiveHour), (.weekly, pool.weekly)]
        .compactMap { slot, window in
          window.flatMap { $0.reaches(threshold: threshold) ? (slot: slot, window: $0) : nil }
        }
    }
    func order(_ entry: (slot: HarnessQuotaPool.Slot, window: HarnessQuotaWindow)) -> (Date, Int) {
      (entry.window.resetsAt ?? .distantFuture, entry.slot == .weekly ? 1 : 0)
    }
    guard let limiting = reached.max(by: { order($0) < order($1) }) else { return nil }
    slot = limiting.slot
    window = limiting.window
  }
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
  /// 定額枠はしきい値へ到達しているが、アダプタ可・非温存・`定額後に使う`・従量課金枠が利用可能なため、
  /// 全候補の定額枠が使えないときの第 2 パスでだけ選べる。
  let canFallbackToOverage: Bool
  /// 第 2 パスで選んだとき、定額枠の上限へ到達済みで従量課金枠を使って継続する。
  let usingOverage: Bool
  /// 定額枠の範囲で利用できない理由。
  let unavailability: HarnessCandidateUnavailability?

  /// 定額枠の範囲で利用できる（第 1 パスの対象）。
  var isUsable: Bool { unavailability == nil }
  /// 定額枠か、全候補の定額枠が使えないときの従量課金枠で利用できる。
  var isLaunchable: Bool { isUsable || canFallbackToOverage }
  var isReserved: Bool { !reservedPoolIds.isEmpty }
  var isThresholdReached: Bool { !reachedPools.isEmpty || runtimeOverageRejected }
  var isHardExhausted: Bool { !exhaustedPools.isEmpty || runtimeOverageRejected }
}

/// 優先順リスト全体の評価と、2 パスで選んだ起動先（定額枠で利用できる最初の候補、無ければ従量課金枠で
/// 利用できる最初の候補）。
struct HarnessChainResolution: Equatable, Sendable {
  let chain: [HarnessFallbackCandidate]
  let evaluations: [HarnessCandidateEvaluation]
  let selectedIndex: Int?

  var selected: HarnessFallbackCandidate? { selectedIndex.map { chain[$0] } }

  /// しきい値到達で使えない候補のうち、最も早く回復する時刻。
  var earliestRecoveryAt: Date? {
    evaluations.compactMap { evaluation -> Date? in
      if case .quotaReached(_, _, _, let recoveryAt?, _) = evaluation.unavailability {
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
    let isPlanAvailable = isAdapterAvailable && reservedPoolIds.isEmpty
    let canFallbackToOverage =
      isPlanAvailable && !reached.isEmpty && !runtimeRejected
      && policy.overagePolicy == .afterPlan && quota?.overage?.availability == .available

    let unavailability: HarnessCandidateUnavailability?
    if !isAdapterAvailable {
      unavailability = .adapterUnavailable(adapterError ?? .adapterNotInstalled(kind))
    } else if !reservedPoolIds.isEmpty {
      unavailability = .reserved(poolIds: reservedPoolIds)
    } else if !reached.isEmpty || runtimeRejected {
      let recovery = HarnessQuotaThresholdRecovery(reachedIn: reached, threshold: policy.threshold)
      let recoveryAt: Date? =
        if let recovery {
          recovery.recoveryAt
        } else {
          runtimeRejectionRecoveryAt(applicable: applicable, quota: quota, now: policy.now)
        }
      unavailability = .quotaReached(
        reachedPools: reached,
        isHardLimit: !exhausted.isEmpty || runtimeRejected,
        limitingSlot: recovery?.slot,
        recoveryAt: recoveryAt,
        overageExhausted: runtimeRejected || quota?.overage?.availability == .exhausted)
    } else {
      unavailability = nil
    }
    return HarnessCandidateEvaluation(
      kind: kind, model: model, isAdapterAvailable: isAdapterAvailable,
      adapterError: adapterError, applicablePools: applicable, reservedPoolIds: reservedPoolIds,
      reachedPools: reached, exhaustedPools: exhausted, runtimeOverageRejected: runtimeRejected,
      canFallbackToOverage: canFallbackToOverage,
      usingOverage: canFallbackToOverage && !exhausted.isEmpty, unavailability: unavailability)
  }

  /// 第 1 パスで定額枠の範囲で利用できる最初の候補を、無ければ第 2 パスで従量課金枠で利用できる最初の
  /// 候補を選ぶ（従量課金枠は全候補の定額枠が使えないときだけ使う）。
  static func resolve(
    chain: [HarnessFallbackCandidate], policy: HarnessFallbackPolicyContext
  ) -> HarnessChainResolution {
    let evaluations = chain.map { evaluate(kind: $0.kind, model: $0.model, policy: policy) }
    return HarnessChainResolution(
      chain: chain, evaluations: evaluations,
      selectedIndex: evaluations.firstIndex(where: \.isUsable)
        ?? evaluations.firstIndex(where: \.canFallbackToOverage))
  }

  /// 従量課金枠の実行時拒否だけで止まっているときの回復時刻（関係する枠の未来の解除時刻の最短）。
  private static func runtimeRejectionRecoveryAt(
    applicable: [HarnessQuotaPool], quota: HarnessCLIQuota?, now: Date
  ) -> Date? {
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
  /// 2 パスで解決する。第 1 パスは選択中のモデル → 全体の優先順の順に定額枠の範囲で利用できる候補、
  /// 第 2 パス（全候補の定額枠が使えないとき）は選択中のモデル → 全体の優先順の順に従量課金枠で利用できる候補。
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
    let isPlanSelected =
      resolution.selectedIndex.map { resolution.evaluations[$0].isUsable } ?? false
    if !isPlanSelected, let kind, draftEvaluation?.canFallbackToOverage == true {
      return .launch(kind: kind, model: model, initialModelMode: draftMode, didFallback: false)
    }
    guard let selected = resolution.selected else { return .allCandidatesUnavailable(resolution) }
    return .launch(
      kind: selected.kind, model: selected.model, initialModelMode: .required, didFallback: true)
  }

  /// 優先順が空なら呼び出し元を継承し、非空なら 2 パスで選んだ候補で起動する。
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
