import Foundation

/// ACP `quota/status` を定額枠と従量課金枠に分けた結果。
struct HarnessQuotaNormalizationResult: Equatable, Sendable {
  let pools: [HarnessQuotaPool]
  let overage: HarnessOverageQuota?

  init(acpStatus: HarnessACPQuotaStatus, kind: HarnessAgentKind) {
    pools = HarnessQuotaPool.from(acpStatus: acpStatus, kind: kind)
    overage = HarnessOverageQuota.from(acpStatus: acpStatus, kind: kind)
  }

  /// 定額枠か、使える・使い切ったと判明している従量課金枠があるか（無ければ利用枠なしとみなす）。
  var hasQuota: Bool {
    !pools.isEmpty || (overage.map { $0.availability != .unavailable } ?? false)
  }
}

/// 3 CLI の公式使用量データ（ACP `quota/status`・`_meta["_claude/rateLimit"]`・`agy usage --json`）を
/// 使用率軸の `HarnessQuotaPool` へ正規化する純粋関数群。`agy` の残量割合だけを使用率へ反転する。
extension HarnessQuotaPool {
  static let claudeBasePoolId = "plan"
  static let codexBasePoolId = "codex"
  /// プラン枠ではない従量課金・クレジット枠。
  private static let nonPlanPoolIds: Set<String> = [
    HarnessOverageQuota.claudePoolId, HarnessOverageQuota.codexPoolId,
  ]
  private static let claudeModelWeeklyPrefix = "seven_day_"
  private static let claudeOverageIncludedWeeklyId = "seven_day_overage_included"

  struct PoolDescriptor: Equatable, Sendable {
    let poolId: String
    let label: String?
    let meter: Meter
  }

  /// ACP `quota/status` / `quota/status_update` を有効な枠グループへ変換する。超過分込み週間枠は通常の週間枠と
  /// 別に保持し、どちらを週間枠の代表にするかはメーターの並び順に依らず `weekly` が決める。
  static func from(acpStatus: HarnessACPQuotaStatus, kind: HarnessAgentKind) -> [HarnessQuotaPool] {
    acpStatus.pools.compactMap { pool in
      guard pool.state != .unavailable, !nonPlanPoolIds.contains(pool.poolId) else { return nil }
      var windows: [Meter: HarnessQuotaWindow] = [:]
      for meter in pool.meters {
        guard let target = meterKind(of: meter, kind: kind) else { continue }
        let used = meter.usedPercent.map { $0 / 100.0 }
        let status =
          meter.status ?? (pool.state == .exhausted && used == nil ? .exceeded : nil)
        guard
          let window = HarnessQuotaWindow(
            usedFraction: used, resetsAt: meter.resetsAt, status: status)
        else { continue }
        windows[target] = windows[target] ?? window
      }
      let isBasePool = pool.poolId == claudeBasePoolId || pool.poolId == codexBasePoolId
      let candidate = HarnessQuotaPool(
        id: pool.poolId, label: isBasePool ? nil : pool.label, fiveHour: windows[.fiveHour],
        weekly: windows[.weekly], weeklyOverageIncluded: windows[.weeklyOverageIncluded])
      return candidate.hasAnyWindow ? candidate : nil
    }
  }

  private static func meterKind(of meter: HarnessACPQuotaMeter, kind: HarnessAgentKind) -> Meter? {
    if kind == .claude, meter.meterId == claudeOverageIncludedWeeklyId {
      return .weeklyOverageIncluded
    }
    switch meter.window {
    case "PT5H": return .fiveHour
    case "P7D": return .weekly
    case nil: break
    default: return nil
    }
    switch kind {
    case .claude:
      if meter.meterId == "five_hour" { return .fiveHour }
      if meter.meterId == "seven_day" { return .weekly }
    case .codex:
      if meter.meterId == "primary" { return .fiveHour }
      if meter.meterId == "secondary" { return .weekly }
    case .agy:
      break
    }
    return nil
  }

  /// `claude` の枠種別（`rateLimitType` / メーター ID）を `quota/status` と共有するプール ID・枠へ写す。
  static func claudePoolDescriptor(for rateLimitType: String) -> PoolDescriptor? {
    switch rateLimitType {
    case "five_hour":
      return PoolDescriptor(poolId: claudeBasePoolId, label: nil, meter: .fiveHour)
    case "seven_day":
      return PoolDescriptor(poolId: claudeBasePoolId, label: nil, meter: .weekly)
    case claudeOverageIncludedWeeklyId:
      return PoolDescriptor(
        poolId: claudeBasePoolId, label: nil, meter: .weeklyOverageIncluded)
    default:
      guard let model = claudeModelSuffix(of: rateLimitType) else { return nil }
      let name = model.prefix(1).uppercased() + model.dropFirst()
      return PoolDescriptor(poolId: rateLimitType, label: "\(name) weekly", meter: .weekly)
    }
  }

  /// `seven_day_<model>` 形式のプール ID からモデル名部分を取り出す。
  static func claudeModelSuffix(of poolId: String) -> String? {
    guard poolId.hasPrefix(claudeModelWeeklyPrefix), poolId != claudeOverageIncludedWeeklyId
    else { return nil }
    let model = poolId.dropFirst(claudeModelWeeklyPrefix.count)
    return model.isEmpty ? nil : String(model)
  }

  /// `_meta["_claude/rateLimit"]` を既存の枠グループへ上書き合成する。適用できない計測値は `nil`。
  static func applyingClaudeRateLimit(
    _ rateLimit: HarnessACPClaudeRateLimit,
    to pools: [HarnessQuotaPool]
  ) -> [HarnessQuotaPool]? {
    guard let type = rateLimit.rateLimitType,
      let descriptor = claudePoolDescriptor(for: type),
      let window = HarnessQuotaWindow(
        usedFraction: rateLimit.utilization,
        resetsAt: rateLimit.resetsAt,
        status: rateLimit.status)
    else {
      return nil
    }
    return replacing(in: pools, descriptor: descriptor, window: window)
  }

  /// 記述子が指す枠グループの枠を差し替える（無ければ枠グループを足す）。
  static func replacing(
    in pools: [HarnessQuotaPool],
    descriptor: PoolDescriptor,
    window: HarnessQuotaWindow
  ) -> [HarnessQuotaPool] {
    var next = pools
    if let index = next.firstIndex(where: { $0.id == descriptor.poolId }) {
      next[index] = next[index].replacing(descriptor.meter, with: window)
    } else {
      let empty = HarnessQuotaPool(
        id: descriptor.poolId, label: descriptor.label, fiveHour: nil, weekly: nil)
      next.append(empty.replacing(descriptor.meter, with: window))
    }
    return next
  }
}

extension HarnessOverageQuota {
  static let claudePoolId = "extra_usage"
  static let codexPoolId = "credits"
  private static let claudeMonthlyCapMeterId = "monthly_cap"
  private static let codexBalanceMeterId = "balance"
  private static let claudeOverageRateLimitType = "overage"

  static func poolId(for kind: HarnessAgentKind) -> String? {
    switch kind {
    case .claude: claudePoolId
    case .codex: codexPoolId
    case .agy: nil
    }
  }

  /// `quota/status` の従量課金枠（`claude` の `extra_usage`、`codex` の `credits`）を取り出す。
  static func from(acpStatus: HarnessACPQuotaStatus, kind: HarnessAgentKind) -> HarnessOverageQuota?
  {
    guard let poolId = poolId(for: kind),
      let pool = acpStatus.pools.first(where: { $0.poolId == poolId })
    else { return nil }
    let meters = pool.meters.map { meter in
      HarnessOverageMeter(
        id: meter.meterId, label: meter.label, used: meter.used, limit: meter.limit,
        remaining: meter.remaining, unit: meter.unit,
        usedFraction: usedFraction(
          percent: meter.usedPercent, used: meter.used, limit: meter.limit),
        resetsAt: meter.resetsAt, status: meter.status)
    }
    let availability: HarnessOverageAvailability
    if pool.state == .unavailable {
      availability = .unavailable
    } else if pool.state == .exhausted
      || meters.contains(where: { isMeterExhausted($0, kind: kind) })
    {
      availability = .exhausted
    } else {
      availability = .available
    }
    let isUnlimited = kind == .codex && pool.state == .available && meters.isEmpty
    return HarnessOverageQuota(
      poolId: poolId, label: pool.label, description: pool.description,
      availability: availability, isUnlimited: isUnlimited, meters: meters)
  }

  private static func usedFraction(percent: Double?, used: Double?, limit: Double?) -> Double? {
    if let percent { return min(max(percent / 100, 0), 1) }
    guard let used, let limit, limit > 0 else { return nil }
    return min(max(used / limit, 0), 1)
  }

  private static func isMeterExhausted(_ meter: HarnessOverageMeter, kind: HarnessAgentKind) -> Bool
  {
    if meter.status == .exceeded { return true }
    if let used = meter.used, let limit = meter.limit, limit > 0, used >= limit { return true }
    return kind == .codex && meter.id == codexBalanceMeterId && meter.remaining == 0
  }

  /// `_meta["_claude/rateLimit"]` の `overage` を従量課金枠へ上書き合成する。`overage` 以外は `nil`。
  static func applyingClaudeRateLimit(
    _ rateLimit: HarnessACPClaudeRateLimit,
    to existing: HarnessOverageQuota?
  ) -> HarnessOverageQuota? {
    guard rateLimit.rateLimitType == claudeOverageRateLimitType else { return nil }
    let availability: HarnessOverageAvailability =
      rateLimit.status == .exceeded ? .exhausted : .available
    return patching(
      existing, poolId: claudePoolId, availability: availability,
      meter: MeterUpdate(
        id: claudeMonthlyCapMeterId,
        usedFraction: rateLimit.utilization.map { min(max($0, 0), 1) },
        resetsAt: rateLimit.resetsAt, status: rateLimit.status))
  }

  /// 実行時の上限到達を従量課金枠へ反映する（対象外なら `nil`）。
  static func applyingRuntimeExceeded(
    _ detail: HarnessTurnQuotaExceeded,
    kind: HarnessAgentKind,
    to existing: HarnessOverageQuota?
  ) -> HarnessOverageQuota? {
    let isOveragePool = detail.poolId.map { [claudePoolId, codexPoolId].contains($0) } ?? false
    let isClaudeOverage =
      kind == .claude && detail.rateLimit?.rateLimitType == claudeOverageRateLimitType
    guard isOveragePool || isClaudeOverage,
      let poolId = detail.poolId ?? poolId(for: kind)
    else { return nil }
    let meterId =
      detail.meterId ?? (kind == .claude ? claudeMonthlyCapMeterId : existing?.meters.first?.id)
    return patching(
      existing, poolId: poolId, availability: .exhausted,
      meter: meterId.map {
        MeterUpdate(
          id: $0, usedFraction: detail.rateLimit?.utilization.map { min(max($0, 0), 1) },
          resetsAt: detail.resetsAt, status: .exceeded)
      })
  }

  /// 従量課金枠の 1 メーターへ上書きする値（`nil` の項目は既存値を残す）。
  private struct MeterUpdate {
    let id: String
    let usedFraction: Double?
    let resetsAt: Date?
    let status: HarnessQuotaWindowStatus?
  }

  private static func patching(
    _ existing: HarnessOverageQuota?,
    poolId: String,
    availability: HarnessOverageAvailability,
    meter update: MeterUpdate?
  ) -> HarnessOverageQuota {
    var meters = existing?.meters ?? []
    if let update {
      let current = meters.first { $0.id == update.id }
      let patched = HarnessOverageMeter(
        id: update.id, label: current?.label, used: current?.used, limit: current?.limit,
        remaining: current?.remaining, unit: current?.unit,
        usedFraction: update.usedFraction ?? current?.usedFraction,
        resetsAt: update.resetsAt ?? current?.resetsAt, status: update.status ?? current?.status)
      if let index = meters.firstIndex(where: { $0.id == update.id }) {
        meters[index] = patched
      } else {
        meters.append(patched)
      }
    }
    return HarnessOverageQuota(
      poolId: existing?.poolId ?? poolId, label: existing?.label,
      description: existing?.description, availability: availability, isUnlimited: false,
      meters: meters, runtimeRejection: existing?.runtimeRejection)
  }
}

extension HarnessCLIQuota {
  /// ターン実行中の上限到達（`-32003`）を反映した利用枠。従量課金枠 → `claude` の `rateLimit` →
  /// 定額枠の `poolId` / `meterId` の順に適用先を 1 つだけ決め、無関係な枠を上限到達にしない。
  /// 適用先の枠を特定できないときは `nil`。
  func applyingRuntimeExceeded(
    _ detail: HarnessTurnQuotaExceeded,
    model: String?,
    at now: Date
  ) -> (pools: [HarnessQuotaPool], overage: HarnessOverageQuota?)? {
    let base = state == .loaded ? pools : []
    if var patched = HarnessOverageQuota.applyingRuntimeExceeded(detail, kind: kind, to: overage) {
      patched.runtimeRejection = runtimeRejection(forModel: model, overage: patched, at: now)
      return (base, patched)
    }
    let identifiesPool =
      detail.poolId != nil || detail.meterId != nil
      || (kind == .claude && detail.rateLimit?.rateLimitType != nil)
    guard identifiesPool else { return nil }
    if kind == .claude, let rateLimit = detail.rateLimit,
      let type = rateLimit.rateLimitType,
      let descriptor = HarnessQuotaPool.claudePoolDescriptor(for: type),
      detail.poolId == nil || detail.poolId == descriptor.poolId,
      let window = HarnessQuotaWindow(
        usedFraction: rateLimit.utilization ?? 1.0,
        resetsAt: rateLimit.resetsAt ?? detail.resetsAt, status: .exceeded)
    {
      return (HarnessQuotaPool.replacing(in: base, descriptor: descriptor, window: window), overage)
    }
    let target = runtimeExceededTarget(detail, model: model, base: base, at: now)
    let existing = base.first { $0.id == target.poolId }
    let existingWindow: HarnessQuotaWindow? =
      switch target.meter {
      case .fiveHour: existing?.fiveHour
      case .weekly, .weeklyOverageIncluded: existing?.weekly
      }
    guard
      let window = HarnessQuotaWindow(
        usedFraction: 1.0, resetsAt: detail.resetsAt ?? existingWindow?.resetsAt,
        status: .exceeded)
    else { return (base, overage) }
    return (HarnessQuotaPool.replacing(in: base, descriptor: target, window: window), overage)
  }

  /// 期限切れも含めたモデルの適用プールを証跡のスコープにし、それらの枠と従量課金枠の未来の解除時刻の最短を
  /// 失効の上限にする（剪定後のプールでは期限切れの枠が見えず、失効させられなくなる）。
  private func runtimeRejection(
    forModel model: String?, overage: HarnessOverageQuota, at now: Date
  ) -> HarnessOverageRuntimeRejection {
    let prePruned = applicablePools(forModel: model, at: nil)
    let windows = prePruned.flatMap { [$0.fiveHour, $0.weekly, $0.weeklyOverageIncluded] }
    let resets = windows.compactMap { $0?.resetsAt } + overage.meters.compactMap(\.resetsAt)
    let expiresAt =
      resets.filter { $0 > now }.min()
      ?? now.addingTimeInterval(HarnessOverageRuntimeRejection.fallbackTTL)
    return HarnessOverageRuntimeRejection(
      rejectedAt: now, scopedPoolIds: Set(prePruned.map(\.id)), expiresAt: expiresAt)
  }

  private func runtimeExceededTarget(
    _ detail: HarnessTurnQuotaExceeded,
    model: String?,
    base: [HarnessQuotaPool],
    at now: Date
  ) -> HarnessQuotaPool.PoolDescriptor {
    let slot: (String) -> HarnessQuotaPool.Meter = { poolId in
      let pool = base.first { $0.id == poolId }
      if pool?.fiveHour != nil { return .fiveHour }
      return pool?.weekly != nil ? .weekly : .fiveHour
    }
    switch kind {
    case .claude:
      if let descriptor = [detail.meterId, detail.poolId].compactMap({ $0 })
        .lazy.compactMap(HarnessQuotaPool.claudePoolDescriptor).first
      {
        return descriptor
      }
      let poolId = HarnessQuotaPool.claudeBasePoolId
      return .init(poolId: poolId, label: nil, meter: slot(poolId))
    case .codex, .agy:
      let poolId =
        detail.poolId ?? applicablePools(forModel: model, at: now).first?.id
        ?? HarnessQuotaPool.codexBasePoolId
      let label = base.first { $0.id == poolId }?.label
      let meter: HarnessQuotaPool.Meter =
        switch detail.meterId {
        case "primary": .fiveHour
        case "secondary": .weekly
        default: slot(poolId)
        }
      return .init(poolId: poolId, label: label, meter: meter)
    }
  }
}
