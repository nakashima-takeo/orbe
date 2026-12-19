import Foundation

/// 温存の照合。`applicablePools` と同じ規則で、利用枠が失効・未取得でもプール ID とモデルだけで判定する。
extension HarnessQuotaPool {
  static func matchesPool(kind: HarnessAgentKind, poolId: String, model: String?) -> Bool {
    let id = poolId.lowercased()
    let lowered = model?.lowercased()
    switch kind {
    case .claude:
      if poolId == claudeBasePoolId { return true }
      guard let lowered, let suffix = claudeModelSuffix(of: poolId) else { return false }
      return lowered.contains(suffix)
    case .codex:
      if poolId == codexBasePoolId { return true }
      guard let lowered else { return false }
      let base = codexBaseModel(lowered)
      return id == base || id == "limit:\(base)"
    case .agy:
      let wantsThirdParty = lowered.map(HarnessCLIQuota.isAgyThirdPartyModel) ?? false
      let markers = wantsThirdParty ? ["3p", "claude", "gpt"] : ["gemini"]
      return markers.contains { id.contains($0) }
    }
  }

  /// 利用枠を取得していないとき、どのモデルにも効くと ID の規則だけから言えるプール集合。
  static func knownBasePoolIds(kind: HarnessAgentKind) -> Set<String> {
    switch kind {
    case .claude: [claudeBasePoolId]
    case .codex: [codexBasePoolId]
    case .agy: []
    }
  }

  static func codexBaseModel(_ lowered: String) -> String {
    lowered.split(separator: "[", maxSplits: 1).first
      .map { $0.trimmingCharacters(in: .whitespaces) } ?? lowered
  }

  /// モデルに効く温存中プール ID。取得済みの適用プールを出現順に、続けて失効・未取得の温存プールのうち照合が
  /// 合うものを生 UTF-8 昇順で返す（`codex` のモデル専用プールが取得済みなら基本プールは足さない）。
  static func reservedPoolIdsForModel(
    kind: HarnessAgentKind,
    model: String?,
    applicablePools: [HarnessQuotaPool],
    reservedPools: Set<HarnessQuotaPoolKey>
  ) -> [String] {
    let reservedIds = Set(reservedPools.filter { $0.kind == kind }.map(\.poolId))
    guard !reservedIds.isEmpty else { return [] }
    let applicableIds = applicablePools.map(\.id)
    var result = applicableIds.filter { reservedIds.contains($0) }
    let hasDedicatedCodexPool =
      kind == .codex && applicableIds.contains { $0 != codexBasePoolId }
    let extra = reservedIds.subtracting(applicableIds).filter { poolId in
      if hasDedicatedCodexPool, poolId == codexBasePoolId { return false }
      return matchesPool(kind: kind, poolId: poolId, model: model)
    }
    result += extra.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    return result
  }
}
