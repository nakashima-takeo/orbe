import Foundation

extension HarnessQuotaPool {
  private static let agyGenericPoolTokens: Set<String> = [
    "3p", "third", "party", "model", "models", "quota", "pool", "default", "all",
  ]

  static func agyIdentifierTokens(_ text: String) -> [String] {
    text.lowercased()
      .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
      .map(String.init)
  }

  func agySpecificTokens(family: String) -> Set<String> {
    guard !isAgySharedFamilyPool(family: family) else { return [] }
    var tokens = Set(Self.agyIdentifierTokens(id))
    tokens.subtract(Self.agyGenericPoolTokens)
    if family == "gemini" { tokens.remove("gemini") }
    return tokens
  }

  func isAgySharedFamilyPool(family: String) -> Bool {
    guard agyFamily == family else { return false }
    let loweredId = id.lowercased()
    if family == "3p" {
      let hasAnthropic = loweredId.contains("claude") || loweredId.contains("anthropic")
      let tokens = Set(Self.agyIdentifierTokens(loweredId))
      let hasOpenAI =
        loweredId.contains("gpt") || loweredId.contains("openai")
        || !tokens.isDisjoint(with: ["o1", "o3", "o4"])
      if hasAnthropic && hasOpenAI { return true }
      return !HarnessCLIQuota.isAgyThirdPartyModel(loweredId)
    }
    if family == "gemini", !loweredId.contains("gemini") {
      return true
    }
    var tokens = Set(Self.agyIdentifierTokens(id))
    tokens.subtract(Self.agyGenericPoolTokens)
    if family == "gemini" { tokens.remove("gemini") }
    return tokens.isEmpty
  }

  func narrowsSharedInferredPool(to incoming: HarnessQuotaPool) -> Bool {
    guard isInferredID, !incoming.isInferredID,
      let family = agyFamily, family == incoming.agyFamily
    else { return false }
    return isAgySharedFamilyPool(family: family)
      && !incoming.isAgySharedFamilyPool(family: family)
  }
}

extension HarnessCLIQuota {
  static func isAgyDefaultModel(_ model: String?) -> Bool {
    guard let lowered = model?.lowercased(), !lowered.isEmpty else { return true }
    return lowered == "default"
  }

  static func agyTargetFamily(for model: String?) -> String? {
    if isAgyDefaultModel(model) { return "gemini" }
    return agyFamily(for: model)
  }

  var agySingleGenericPool: HarnessQuotaPool? {
    guard !isPartial, pools.count == 1, let single = pools.first, single.agyFamily == nil else {
      return nil
    }
    return single
  }

  func applicableAgyPools(
    forModel model: String?, candidates: [HarnessQuotaPool]
  ) -> [HarnessQuotaPool] {
    if let family = Self.agyTargetFamily(for: model) {
      let familyPools = pools.filter { $0.agyFamily == family }
      if !familyPools.isEmpty {
        let familyCandidates = candidates.filter { $0.agyFamily == family }
        if familyPools.count == 1 && !isPartial { return familyCandidates }
        if Self.isAgyDefaultModel(model) { return familyCandidates }
        let shared = familyPools.filter { $0.isAgySharedFamilyPool(family: family) }
        let modelTokens = Set(HarnessQuotaPool.agyIdentifierTokens(model?.lowercased() ?? ""))
        let specific = familyPools.filter { pool in
          let tokens = pool.agySpecificTokens(family: family)
          return !tokens.isEmpty && tokens.isSubset(of: modelTokens)
        }
        let matchedIds: Set<String>
        if !specific.isEmpty {
          matchedIds = Set(specific.map(\.id)).union(shared.map(\.id))
        } else if !shared.isEmpty {
          matchedIds = Set(shared.map(\.id))
        } else {
          matchedIds = isPartial ? [] : Set(familyPools.map(\.id))
        }
        return familyCandidates.filter { matchedIds.contains($0.id) }
      }
    }
    guard let single = agySingleGenericPool else { return [] }
    return candidates.filter { $0.id == single.id }
  }
}
