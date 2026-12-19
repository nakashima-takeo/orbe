import Foundation

/// Usage 表示の閾値トーン（通常は無彩色、警告は待ち色、危険は赤）。
enum HarnessUsageTone: Equatable, Sendable {
  case normal
  case warning
  case danger
}

/// コンテキスト使用量・プラン使用率の閾値判定と、ロケール非依存の枠名・数値・時間整形を担う純粋ヘルパ。
enum HarnessUsagePresentation {
  /// コンテキスト使用率のトーン（`>= 90%` 危険、`70%...89%` 警告）。
  static func contextTone(percent: Int) -> HarnessUsageTone {
    if percent >= 90 { return .danger }
    if percent >= 70 { return .warning }
    return .normal
  }

  /// 使用率表示に使う整数パーセント（計測値が無く超過状態なら 100、それ以外は 0）。
  static func usedPercent(_ window: HarnessQuotaWindow) -> Int {
    window.usedPercent ?? (window.status == .exceeded ? 100 : 0)
  }

  /// プラン使用率のトーン（退避しきい値への到達または `>= 95%` で危険、`80%...94%` または警告状態で警告）。
  static func quotaTone(
    _ window: HarnessQuotaWindow, threshold: HarnessFallbackThreshold
  ) -> HarnessUsageTone {
    let percent = usedPercent(window)
    if window.reaches(threshold: threshold) || percent >= 95 { return .danger }
    if window.status == .warning || percent >= 80 { return .warning }
    return .normal
  }

  /// 枠の表示名（UI 言語に依らず `5h` / `7d`）。
  static func windowLabel(_ slot: HarnessQuotaPool.Slot) -> String {
    switch slot {
    case .fiveHour: "5h"
    case .weekly: "7d"
    }
  }

  /// トークン数（`64.2k` / `200k` / `1.2M`。`.0` は省く）。
  static func formatTokens(_ count: Int64) -> String {
    if count < 1_000 { return "\(count)" }
    let thousands = (Double(count) / 100).rounded() / 10
    if thousands < 1_000 { return trimmed(thousands) + "k" }
    let millions = (Double(count) / 100_000).rounded() / 10
    return trimmed(millions) + "M"
  }

  /// 累積コスト（USD は `$0.42`、他通貨は `0.42 EUR`）。
  static func formatCost(_ cost: HarnessContextCost) -> String {
    let amount = String(format: "%.2f", locale: posix, cost.amount)
    if cost.currency.uppercased() == "USD" { return "$\(amount)" }
    return "\(amount) \(cost.currency)"
  }

  /// リセットまでの残り時間（`<1m` / `42m` / `3h 12m` / `4d 6h`）。失効済み・不明は `nil`。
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

  /// 有効な枠グループを、指定モデルの代表プールを先頭に、残りを元の順で並べる。
  static func orderedActivePools(
    quota: HarnessCLIQuota,
    forModel modelId: String?,
    at now: Date
  ) -> [HarnessQuotaPool] {
    let active = quota.activePools(at: now)
    guard let primary = quota.primaryPool(forModel: modelId, at: now) else { return active }
    return [primary] + active.filter { $0.id != primary.id }
  }

  /// 現在の利用枠に無い（未取得・失効）プールの表示名。失効した枠の名前、`claude` のモデル別週間枠の規則、
  /// プール ID の順に解決する。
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
