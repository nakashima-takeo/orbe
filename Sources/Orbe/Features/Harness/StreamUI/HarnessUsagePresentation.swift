import Foundation

enum HarnessUsageTone: Equatable, Sendable {
  case normal
  case warning
  case danger
}

enum HarnessUsagePresentation {
  static func contextTone(percent: Int) -> HarnessUsageTone {
    if percent >= 90 { return .danger }
    if percent >= 70 { return .warning }
    return .normal
  }

  static func usedPercent(_ window: HarnessQuotaWindow) -> Int {
    window.usedPercent ?? (window.status == .exceeded ? 100 : 0)
  }

  static func quotaTone(
    _ window: HarnessQuotaWindow, threshold: HarnessFallbackThreshold
  ) -> HarnessUsageTone {
    let percent = usedPercent(window)
    if window.reaches(threshold: threshold) || percent >= 95 { return .danger }
    if window.status == .warning || percent >= 80 { return .warning }
    return .normal
  }

  static func windowLabel(_ slot: HarnessQuotaPool.Slot) -> String {
    switch slot {
    case .fiveHour: "5h"
    case .weekly: "7d"
    }
  }

  static func formatTokens(_ count: Int64) -> String {
    if count < 1_000 { return "\(count)" }
    let thousands = (Double(count) / 100).rounded() / 10
    if thousands < 1_000 { return trimmed(thousands) + "k" }
    let millions = (Double(count) / 100_000).rounded() / 10
    return trimmed(millions) + "M"
  }

  static func formatCost(_ cost: HarnessContextCost) -> String {
    let amount = String(format: "%.2f", locale: posix, cost.amount)
    if cost.currency.uppercased() == "USD" { return "$\(amount)" }
    return "\(amount) \(cost.currency)"
  }

  static func formatResetRemaining(resetsAt: Date?, now: Date) -> String? {
    guard let resetsAt else { return nil }
    let seconds = Int(resetsAt.timeIntervalSince(now))
    guard seconds > 0 else { return nil }
    if seconds < 60 { return "<1m" }
    if seconds < 3_600 { return "\(seconds / 60)m" }
    if seconds < 86_400 {
      let minutes = (seconds % 3_600) / 60
      return "\(seconds / 3_600)h " + String(format: "%02d", locale: posix, minutes) + "m"
    }
    return "\(seconds / 86_400)d \((seconds % 86_400) / 3_600)h"
  }

  static func orderedActivePools(
    quota: HarnessCLIQuota,
    forModel modelId: String?,
    hints: HarnessQuotaModelHints,
    at now: Date
  ) -> [HarnessQuotaPool] {
    let active = quota.activePools(at: now)
    guard let primary = quota.primaryPool(forModel: modelId, hints: hints, at: now) else {
      return active
    }
    return [primary] + active.filter { $0.id != primary.id }
  }

  static func poolLabel(poolId: String, quota: HarnessCLIQuota) -> String {
    if let label = quota.pools.first(where: { $0.id == poolId })?.label { return label }
    if quota.kind == .claude, let label = HarnessQuotaPool.claudePoolDescriptor(for: poolId)?.label
    {
      return label
    }
    return poolId
  }

  private static let posix = Locale(identifier: "en_US_POSIX")

  private static func trimmed(_ value: Double) -> String {
    if value == value.rounded() { return "\(Int(value))" }
    return String(format: "%.1f", locale: posix, value)
  }
}
