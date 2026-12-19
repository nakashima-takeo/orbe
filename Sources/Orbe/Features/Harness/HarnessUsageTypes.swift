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

  var isExhausted: Bool { status == .exceeded || (usedFraction ?? 0) >= 1.0 }

  /// 退避しきい値へ到達したか（`100%` は上限到達のみ）。
  func reaches(threshold: HarnessFallbackThreshold) -> Bool {
    if threshold == .limitOnly { return isExhausted }
    return status == .exceeded || (usedPercent ?? 0) >= threshold.rawValue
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

  var windows: [HarnessQuotaWindow] { [fiveHour, weekly].compactMap { $0 } }
  var isExhausted: Bool { windows.contains(where: \.isExhausted) }
  var exhaustedWindows: [HarnessQuotaWindow] { windows.filter(\.isExhausted) }

  func reaches(threshold: HarnessFallbackThreshold) -> Bool {
    windows.contains { $0.reaches(threshold: threshold) }
  }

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

enum HarnessOverageAvailability: Equatable, Sendable {
  case available
  case exhausted
  case unavailable
}

/// 従量課金枠の計測値 1 つ（`claude` の `monthly_cap`、`codex` の `balance` / `spend_cap` 等）。
struct HarnessOverageMeter: Equatable, Sendable {
  let id: String
  let label: String?
  let used: Double?
  let limit: Double?
  let remaining: Double?
  let unit: String?
  let usedFraction: Double?
  let resetsAt: Date?
  let status: HarnessQuotaWindowStatus?
}

/// 従量課金枠の実行時拒否（`-32003`）から、その後に始めた `quota/status` の取得が完了するまでの過渡的な証跡。
struct HarnessOverageRuntimeRejection: Equatable, Sendable {
  /// 失効の上限時刻を決められないときの安全側の有効期間。
  static let fallbackTTL: TimeInterval = 300

  let rejectedAt: Date
  /// 拒否を受けたモデルに効くプール ID（期限切れも含む）。空なら CLI の全モデルへ効く。
  let scopedPoolIds: Set<String>
  /// 失効の上限時刻（関係する枠の未来の解除時刻のうち最短。無ければ `rejectedAt + fallbackTTL`）。
  let expiresAt: Date
}

/// 定額枠とは別に持つ従量課金枠（`claude` の `extra_usage`、`codex` の `credits`）。
struct HarnessOverageQuota: Equatable, Sendable {
  let poolId: String
  let label: String?
  let description: String?
  let availability: HarnessOverageAvailability
  let isUnlimited: Bool
  let meters: [HarnessOverageMeter]
  var runtimeRejection: HarnessOverageRuntimeRejection?
}

/// 1 モデルに効く全プールの積で見た上限到達の評価。
struct HarnessQuotaExhaustionSummary: Equatable, Sendable {
  let applicablePools: [HarnessQuotaPool]
  let exhaustedPools: [HarnessQuotaPool]
  /// 超過中の全ウィンドウが解ける時刻（1 つでも解除時刻が不明なら `nil`）。
  let recoveryAt: Date?

  var isExhausted: Bool { !exhaustedPools.isEmpty }

  init(applicablePools: [HarnessQuotaPool]) {
    self.applicablePools = applicablePools
    let exhausted = applicablePools.filter(\.isExhausted)
    self.exhaustedPools = exhausted
    let resets = exhausted.flatMap(\.exhaustedWindows).map(\.resetsAt)
    if resets.isEmpty || resets.contains(where: { $0 == nil }) {
      self.recoveryAt = nil
    } else {
      self.recoveryAt = resets.compactMap { $0 }.max()
    }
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
  let overage: HarnessOverageQuota?

  var id: HarnessAgentKind { kind }

  init(
    kind: HarnessAgentKind,
    state: HarnessQuotaLoadState,
    pools: [HarnessQuotaPool],
    updatedAt: Date?,
    isRefreshing: Bool,
    overage: HarnessOverageQuota? = nil
  ) {
    self.kind = kind
    self.state = state
    self.pools = pools
    self.updatedAt = updatedAt
    self.isRefreshing = isRefreshing
    self.overage = overage
  }

  static func idle(_ kind: HarnessAgentKind) -> HarnessCLIQuota {
    HarnessCLIQuota(kind: kind, state: .idle, pools: [], updatedAt: nil, isRefreshing: false)
  }

  func activePools(at now: Date) -> [HarnessQuotaPool] {
    pools.compactMap { $0.pruningExpired(at: now) }
  }

  /// 指定モデルの代表プール（`applicablePools` の先頭。モデル未指定時だけ候補の先頭で補う）。
  func primaryPool(forModel modelId: String? = nil, at now: Date? = nil) -> HarnessQuotaPool? {
    if let first = applicablePools(forModel: modelId, at: now).first { return first }
    guard modelId == nil else { return nil }
    return candidatePools(at: now).first
  }

  /// 指定モデルに効く全プール（3 CLI のモデルとプールの対応はここだけが持つ）。
  func applicablePools(forModel modelId: String?, at now: Date? = nil) -> [HarnessQuotaPool] {
    let candidates = candidatePools(at: now)
    guard !candidates.isEmpty else { return [] }
    let model = modelId?.lowercased()
    switch kind {
    case .claude:
      var result = candidates.filter { $0.id == HarnessQuotaPool.claudeBasePoolId }
      if let model {
        result += candidates.filter { pool in
          HarnessQuotaPool.claudeModelSuffix(of: pool.id).map { model.contains($0) } ?? false
        }
      }
      if !result.isEmpty { return result }
      return candidates.first { HarnessQuotaPool.claudeModelSuffix(of: $0.id) == nil }
        .map { [$0] } ?? []
    case .codex:
      if let model {
        let base = HarnessQuotaPool.codexBaseModel(model)
        if let matched = candidates.first(where: { pool in
          let id = pool.id.lowercased()
          return id == base || id == "limit:\(base)"
        }) {
          return [matched]
        }
      }
      let fallback =
        candidates.first { $0.id == HarnessQuotaPool.codexBasePoolId } ?? candidates.first
      return fallback.map { [$0] } ?? []
    case .agy:
      let wantsThirdParty = model.map(Self.isAgyThirdPartyModel) ?? false
      let markers = wantsThirdParty ? ["3p", "claude", "gpt"] : ["gemini"]
      let matched = candidates.first { pool in
        let haystack = "\(pool.id) \(pool.label ?? "")".lowercased()
        return markers.contains { haystack.contains($0) }
      }
      return (matched ?? candidates.first).map { [$0] } ?? []
    }
  }

  /// 直前の従量課金枠の実行時拒否が、まだ失効しておらずこのモデルに効くか。拒否を受けたモデルのプール集合が
  /// このモデルのプール集合に含まれるときだけ効く（`Opus` 専用枠の拒否で `Sonnet` を巻き込まない）。
  func isRuntimeOverageRejectionActive(forModel modelId: String?, at now: Date) -> Bool {
    guard let overage, overage.availability == .exhausted,
      let rejection = overage.runtimeRejection, now < rejection.expiresAt
    else { return false }
    guard !rejection.scopedPoolIds.isEmpty else { return true }
    var candidatePoolIds = Set(applicablePools(forModel: modelId, at: nil).map(\.id))
    if candidatePoolIds.isEmpty {
      candidatePoolIds = HarnessQuotaPool.knownBasePoolIds(kind: kind)
    }
    return rejection.scopedPoolIds.isSubset(of: candidatePoolIds)
  }

  func exhaustionSummary(forModel modelId: String?, at now: Date? = nil)
    -> HarnessQuotaExhaustionSummary
  {
    HarnessQuotaExhaustionSummary(applicablePools: applicablePools(forModel: modelId, at: now))
  }

  func hasExpiredWindow(at now: Date) -> Bool {
    pools.contains { pool in
      (pool.fiveHour?.isExpired(at: now) ?? false) || (pool.weekly?.isExpired(at: now) ?? false)
    }
  }

  private func candidatePools(at now: Date?) -> [HarnessQuotaPool] {
    now.map { activePools(at: $0) } ?? pools.filter(\.hasAnyWindow)
  }

  /// `agy` のモデル ID が Gemini 以外（Anthropic・OpenAI 系）か。
  static func isAgyThirdPartyModel(_ model: String) -> Bool {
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
  /// ターン実行中の上限到達（`claude` / `codex` の `-32003`）。
  case quotaExceeded(kind: HarnessAgentKind, model: String?, detail: HarnessTurnQuotaExceeded)
}

/// 未接続時のプラン使用量取得 1 回分の結果。
enum HarnessUsageFetchOutcome: Equatable, Sendable {
  /// 定額枠または従量課金枠を取得した。
  case loaded(pools: [HarnessQuotaPool], overage: HarnessOverageQuota?)
  /// 未導入・未認証・API キー課金等で枠が無いことが確定した。
  case unavailable
  /// 通信異常・タイムアウト・取消などの一時的な失敗。
  case failed
}
