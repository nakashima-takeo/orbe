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
    if isInferredID { return true }
    let loweredId = id.lowercased()
    if family == "3p" {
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
}

extension HarnessCLIQuota {
  static func agyTargetFamily(for model: String?) -> String? {
    guard let lowered = model?.lowercased(), !lowered.isEmpty, lowered != "default" else {
      return "gemini"
    }
    return agyFamily(for: lowered)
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
    if let family = Self.agyTargetFamily(for: model),
      pools.contains(where: { $0.agyFamily == family })
    {
      let familyCandidates = candidates.filter { $0.agyFamily == family }
      guard familyCandidates.count > 1 else { return familyCandidates }
      let shared = familyCandidates.filter { $0.isAgySharedFamilyPool(family: family) }
      guard let lowered = model?.lowercased(), !lowered.isEmpty, lowered != "default" else {
        return familyCandidates
      }
      let modelTokens = Set(HarnessQuotaPool.agyIdentifierTokens(lowered))
      let specific = familyCandidates.filter { pool in
        let tokens = pool.agySpecificTokens(family: family)
        return !tokens.isEmpty && tokens.isSubset(of: modelTokens)
      }
      if !specific.isEmpty {
        let matchedIds = Set(specific.map(\.id)).union(shared.map(\.id))
        return familyCandidates.filter { matchedIds.contains($0.id) }
      }
      return shared.isEmpty ? familyCandidates : shared
    }
    guard let single = agySingleGenericPool else { return [] }
    return candidates.filter { $0.id == single.id }
  }
}
