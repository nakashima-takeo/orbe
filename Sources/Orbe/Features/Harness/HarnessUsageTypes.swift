import Foundation

/// 会話セッションの累積コスト。
struct HarnessContextCost: Equatable, Sendable {
  let amount: Double
  let currency: String
}

/// 会話セッション 1 つ分の現在のコンテキスト使用量（非永続）。
struct HarnessContextUsage: Equatable, Sendable {
  let usedTokens: Int64
  let contextWindowSize: Int64
  let cost: HarnessContextCost?

  /// コンテキスト使用率（0.0...1.0 へクランプ、`contextWindowSize <= 0` は 0.0）。
  var usageFraction: Double {
    guard contextWindowSize > 0 else { return 0 }
    return min(max(Double(usedTokens) / Double(contextWindowSize), 0), 1)
  }

  /// 表示用パーセント整数（0...100 の四捨五入）。
  var usagePercent: Int {
    Int((usageFraction * 100).rounded())
  }
}

enum HarnessQuotaWindowStatus: Equatable, Sendable {
  case ok
  case warning
  case exceeded
}

/// 5 時間枠または週間枠 1 つ分の使用率計測値（0.0 は未使用、1.0 は上限到達）。
/// 不変条件: `usedFraction != nil || status == .exceeded` を満たすときのみ生成する。
struct HarnessQuotaWindow: Equatable, Sendable {
  let usedFraction: Double?
  let resetsAt: Date?
  let status: HarnessQuotaWindowStatus?

  init?(
    usedFraction: Double?,
    resetsAt: Date?,
    status: HarnessQuotaWindowStatus?
  ) {
    let clamped: Double? = usedFraction.flatMap { value in
      value.isFinite ? min(max(value, 0), 1) : nil
    }
    guard clamped != nil || status == .exceeded else { return nil }
    self.usedFraction = clamped
    self.resetsAt = resetsAt
    self.status = status
  }

  /// 使用率の整数パーセント（0...100 の四捨五入。計測値が無ければ `nil`）。
  var usedPercent: Int? {
    usedFraction.map { Int(($0 * 100).rounded()) }
  }

  func isExpired(at now: Date) -> Bool {
    guard let resetsAt else { return false }
    return resetsAt <= now
  }
}

/// 1 つの枠グループ（例: `claude` の基本枠 `plan`、モデル別週間枠、`agy` の Gemini 系・他社系）。
struct HarnessQuotaPool: Equatable, Sendable, Identifiable {
  /// 表示上の枠。
  enum Slot: Equatable, Sendable {
    case fiveHour
    case weekly
  }

  /// 正規化と合流の単位になる計測値の種別。
  enum Meter: Hashable, Sendable {
    case fiveHour
    case weekly
    /// `claude` の超過分込み週間枠（`seven_day_overage_included`）。
    case weeklyOverageIncluded
  }

  let id: String
  let label: String?
  let fiveHour: HarnessQuotaWindow?
  private let standardWeekly: HarnessQuotaWindow?
  /// 超過分込み週間枠。通常の週間枠が無いときだけ `weekly` の代表値になる。
  let weeklyOverageIncluded: HarnessQuotaWindow?

  /// 週間枠の代表値（通常の週間枠を優先し、無ければ超過分込み週間枠）。
  var weekly: HarnessQuotaWindow? { standardWeekly ?? weeklyOverageIncluded }

  init(
    id: String,
    label: String?,
    fiveHour: HarnessQuotaWindow?,
    weekly: HarnessQuotaWindow?,
    weeklyOverageIncluded: HarnessQuotaWindow? = nil
  ) {
    self.id = id
    self.label = label
    self.fiveHour = fiveHour
    self.standardWeekly = weekly
    self.weeklyOverageIncluded = weeklyOverageIncluded
  }

  var hasAnyWindow: Bool { fiveHour != nil || weekly != nil }

  func pruningExpired(at now: Date) -> HarnessQuotaPool? {
    let live: (HarnessQuotaWindow?) -> HarnessQuotaWindow? = { window in
      window.flatMap { $0.isExpired(at: now) ? nil : $0 }
    }
    let next = HarnessQuotaPool(
      id: id, label: label, fiveHour: live(fiveHour), weekly: live(standardWeekly),
      weeklyOverageIncluded: live(weeklyOverageIncluded))
    return next.hasAnyWindow ? next : nil
  }

  func replacing(_ meter: Meter, with window: HarnessQuotaWindow) -> HarnessQuotaPool {
    HarnessQuotaPool(
      id: id, label: label,
      fiveHour: meter == .fiveHour ? window : fiveHour,
      weekly: meter == .weekly ? window : standardWeekly,
      weeklyOverageIncluded: meter == .weeklyOverageIncluded ? window : weeklyOverageIncluded)
  }
}

enum HarnessQuotaLoadState: Equatable, Sendable {
  case idle
  case loading
  case loaded
  case unavailable
}

/// 1 CLI 分のプラン使用量（アプリ全体で共有）。
struct HarnessCLIQuota: Equatable, Sendable, Identifiable {
  let kind: HarnessAgentKind
  let state: HarnessQuotaLoadState
  let pools: [HarnessQuotaPool]
  let updatedAt: Date?
  let isRefreshing: Bool

  var id: HarnessAgentKind { kind }

  static func idle(_ kind: HarnessAgentKind) -> HarnessCLIQuota {
    HarnessCLIQuota(kind: kind, state: .idle, pools: [], updatedAt: nil, isRefreshing: false)
  }

  func activePools(at now: Date) -> [HarnessQuotaPool] {
    pools.compactMap { $0.pruningExpired(at: now) }
  }

  func primaryPool(forModel modelId: String? = nil, at now: Date? = nil) -> HarnessQuotaPool? {
    let candidates = now.map { activePools(at: $0) } ?? pools.filter(\.hasAnyWindow)
    guard !candidates.isEmpty else { return nil }
    return Self.selectPrimaryPool(from: candidates, kind: kind, modelId: modelId)
  }

  func hasExpiredWindow(at now: Date) -> Bool {
    pools.contains { pool in
      (pool.fiveHour?.isExpired(at: now) ?? false) || (pool.weekly?.isExpired(at: now) ?? false)
    }
  }

  static func selectPrimaryPool(
    from candidates: [HarnessQuotaPool],
    kind: HarnessAgentKind,
    modelId: String?
  ) -> HarnessQuotaPool? {
    let model = modelId?.lowercased()
    switch kind {
    case .claude:
      if let plan = candidates.first(where: { $0.id == HarnessQuotaPool.claudeBasePoolId }) {
        return plan
      }
      if let model,
        let matched = candidates.first(where: { pool in
          HarnessQuotaPool.claudeModelSuffix(of: pool.id).map { model.contains($0) } ?? false
        })
      {
        return matched
      }
    case .codex:
      if let model {
        let base = model.split(separator: "[", maxSplits: 1).first.map {
          $0.trimmingCharacters(in: .whitespaces)
        }
        if let matched = candidates.first(where: { $0.id.lowercased() == base }) {
          return matched
        }
      }
      if let codex = candidates.first(where: { $0.id == HarnessQuotaPool.codexBasePoolId }) {
        return codex
      }
    case .agy:
      let wantsThirdParty = model.map(Self.isAgyThirdPartyModel) ?? false
      let markers = wantsThirdParty ? ["3p", "claude", "gpt"] : ["gemini"]
      if let matched = candidates.first(where: { pool in
        let haystack = "\(pool.id) \(pool.label ?? "")".lowercased()
        return markers.contains { haystack.contains($0) }
      }) {
        return matched
      }
    }
    return candidates.first
  }

  /// `agy` のモデル ID が Gemini 以外（Anthropic・OpenAI 系）か。
  private static func isAgyThirdPartyModel(_ model: String) -> Bool {
    if ["claude", "gpt", "openai", "anthropic"].contains(where: { model.contains($0) }) {
      return true
    }
    let leaf = model.split(separator: "/").last.map(String.init) ?? model
    return ["o1", "o3", "o4"].contains { leaf.hasPrefix($0) }
  }
}

/// ハーネス実行層からプラン使用量ストアへ届く通知。
enum HarnessUsageSignal: Equatable, Sendable {
  case quotaStatusUpdated(kind: HarnessAgentKind, status: HarnessACPQuotaStatus)
  case claudeRateLimitReceived(HarnessACPClaudeRateLimit)
  case quotaCapableSessionConnected(kind: HarnessAgentKind)
  case turnCompleted(kind: HarnessAgentKind, isRoot: Bool)
}

/// 未接続時のプラン使用量取得 1 回分の結果。
enum HarnessUsageFetchOutcome: Equatable, Sendable {
  /// 有効な枠グループを 1 件以上取得した。
  case loaded([HarnessQuotaPool])
  /// 未導入・未認証・API キー課金等で枠が無いことが確定した。
  case unavailable
  /// 通信異常・タイムアウト・取消などの一時的な失敗。
  case failed
}
