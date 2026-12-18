import Foundation

/// 3 CLI の公式使用量データ（ACP `quota/status`・`_meta["_claude/rateLimit"]`・`agy usage --json`）を
/// 使用率軸の `HarnessQuotaPool` へ正規化する純粋関数群。`agy` の残量割合だけを使用率へ反転する。
extension HarnessQuotaPool {
  static let claudeBasePoolId = "plan"
  static let codexBasePoolId = "codex"
  /// プラン枠ではない従量課金・クレジット枠。
  private static let nonPlanPoolIds: Set<String> = ["extra_usage", "credits"]
  private static let claudeModelWeeklyPrefix = "seven_day_"
  private static let claudeOverageIncludedWeeklyId = "seven_day_overage_included"

  struct ClaudePoolDescriptor: Equatable, Sendable {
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
  static func claudePoolDescriptor(for rateLimitType: String) -> ClaudePoolDescriptor? {
    switch rateLimitType {
    case "five_hour":
      return ClaudePoolDescriptor(poolId: claudeBasePoolId, label: nil, meter: .fiveHour)
    case "seven_day":
      return ClaudePoolDescriptor(poolId: claudeBasePoolId, label: nil, meter: .weekly)
    case claudeOverageIncludedWeeklyId:
      return ClaudePoolDescriptor(
        poolId: claudeBasePoolId, label: nil, meter: .weeklyOverageIncluded)
    default:
      guard let model = claudeModelSuffix(of: rateLimitType) else { return nil }
      let name = model.prefix(1).uppercased() + model.dropFirst()
      return ClaudePoolDescriptor(poolId: rateLimitType, label: "\(name) weekly", meter: .weekly)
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

/// `agy usage --json` の解析結果。
enum HarnessAgyUsageParse: Equatable, Sendable {
  case pools([HarnessQuotaPool])
  /// 未認証・利用不可などの明示ステータス。
  case unavailable
  /// JSON として解釈できない、または必須構造を欠く。
  case malformed

  private static let unavailableStatusMarkers = [
    "AUTH", "LOGIN", "LOGGED", "UNAVAILABLE", "PERMISSION",
  ]
  private static let labelLimit = 80

  static func parse(_ data: Data) -> HarnessAgyUsageParse {
    guard let root = HarnessJSONValue.parse(line: data), let status = root["status"]?.stringValue
    else {
      return .malformed
    }
    guard status == "SUCCESS" else {
      let upper = status.uppercased()
      return unavailableStatusMarkers.contains { upper.contains($0) } ? .unavailable : .malformed
    }
    guard let command = root["command"], command["name"]?.stringValue == "usage",
      let groups = command["data"]?["groups"]?.arrayValue
    else {
      return .malformed
    }
    return .pools(groups.compactMap(decodeGroup))
  }

  private static func decodeGroup(_ value: HarnessJSONValue) -> HarnessQuotaPool? {
    guard let group = value.objectValue, let buckets = group["buckets"]?.arrayValue else {
      return nil
    }
    let label = HarnessTextSanitizer.sanitizeOptionalTitle(
      group["name"]?.stringValue, limit: labelLimit)
    var fiveHour: HarnessQuotaWindow?
    var weekly: HarnessQuotaWindow?
    var bucketIds: [String] = []
    for bucket in buckets {
      guard let obj = bucket.objectValue else { continue }
      if let id = obj["id"]?.stringValue, !id.isEmpty { bucketIds.append(id) }
      let window = HarnessQuotaWindow(
        usedFraction: obj["remaining_fraction"]?.numberValue.map { 1.0 - $0 },
        resetsAt: obj["reset_time"]?.stringValue.flatMap(HarnessACPDecode.rfc3339Date),
        status: nil)
      switch obj["window"]?.stringValue {
      case "5h": fiveHour = fiveHour ?? window
      case "weekly": weekly = weekly ?? window
      default: continue
      }
    }
    guard let id = groupId(bucketIds: bucketIds, label: label) else { return nil }
    let pool = HarnessQuotaPool(id: id, label: label, fiveHour: fiveHour, weekly: weekly)
    return pool.hasAnyWindow ? pool : nil
  }

  /// バケット ID の共通接頭辞（`gemini-5h` → `gemini`、`3p-weekly` → `3p`）をグループ ID とする。
  private static func groupId(bucketIds: [String], label: String?) -> String? {
    if let first = bucketIds.first, let dash = first.lastIndex(of: "-") {
      let prefix = String(first[..<dash])
      if !prefix.isEmpty { return prefix }
    }
    return label?.lowercased()
  }
}
