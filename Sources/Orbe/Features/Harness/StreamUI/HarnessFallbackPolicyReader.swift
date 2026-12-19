import Foundation

/// 切替条件（実効のしきい値と従量課金枠の方針）。
struct HarnessFallbackConditions: Equatable, Sendable {
  let threshold: HarnessFallbackThreshold
  let overagePolicy: HarnessOveragePolicy

  static let defaults = Self(
    threshold: HarnessFallbackThreshold.defaultValue,
    overagePolicy: HarnessOveragePolicy.defaultValue)
}

/// 画面側がフォールバックの判定材料を読む口。タブが属する workspace の実効設定と設定 DB の温存を都度読む。
/// `body` の中で `revision` と `reservedPools()` を読むと、判定材料の変更で再描画される。
@MainActor
struct HarnessFallbackPolicyReader {
  var signals: HarnessFallbackPolicySignals?
  var readConditions: () -> HarnessFallbackConditions = { .defaults }
  var reservedPools: () -> Set<HarnessQuotaPoolKey> = { [] }
  /// 温存を切り替えられるか（設定 DB を使えないときは `false`）。
  var canEditReserve: () -> Bool = { false }
  var setReserved: (_ reserved: Bool, _ pool: HarnessQuotaPoolKey) -> Void = { _, _ in }
  /// `エージェント › ハーネスのフォールバック` を開く。
  var openSettings: () -> Void = {}

  var revision: UInt64 { signals?.revision ?? 0 }

  var conditions: HarnessFallbackConditions { readConditions() }

  func isReserved(kind: HarnessAgentKind, poolId: String) -> Bool {
    reservedPools().contains(HarnessQuotaPoolKey(kind: kind, poolId: poolId))
  }

  /// 判定の文脈。アダプタ診断を渡さないときはアダプタの可否を判定に含めない（使用量・温存だけの判定）。
  func context(
    quotasByKind: [HarnessAgentKind: HarnessCLIQuota],
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]? = nil,
    now: Date
  ) -> HarnessFallbackPolicyContext {
    let conditions = conditions
    return HarnessFallbackPolicyContext(
      threshold: conditions.threshold,
      overagePolicy: conditions.overagePolicy,
      reservedPools: reservedPools(),
      quotasByKind: quotasByKind,
      adapterStatuses: adapterStatuses,
      now: now)
  }
}
