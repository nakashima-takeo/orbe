import Foundation

struct HarnessACPCost: Equatable, Sendable {
  let amount: Double
  let currency: String
}

struct HarnessACPClaudeRateLimit: Equatable, Sendable {
  let rateLimitType: String?
  let status: HarnessQuotaWindowStatus?
  let utilization: Double?
  let resetsAt: Date?
}

struct HarnessACPUsageUpdate: Equatable, Sendable {
  let used: Int64?
  let size: Int64?
  let cost: HarnessACPCost?
  let claudeRateLimit: HarnessACPClaudeRateLimit?
}

enum HarnessQuotaPoolState: Equatable, Sendable {
  case available
  case exhausted
  case unavailable
}

struct HarnessACPQuotaMeter: Equatable, Sendable {
  let meterId: String
  let label: String?
  let usedPercent: Double?
  let window: String?
  let resetsAt: Date?
  let status: HarnessQuotaWindowStatus?
  let used: Double?
  let limit: Double?
  let remaining: Double?
  let unit: String?

  init(
    meterId: String,
    label: String?,
    usedPercent: Double?,
    window: String?,
    resetsAt: Date?,
    status: HarnessQuotaWindowStatus?,
    used: Double? = nil,
    limit: Double? = nil,
    remaining: Double? = nil,
    unit: String? = nil
  ) {
    self.meterId = meterId
    self.label = label
    self.usedPercent = usedPercent
    self.window = window
    self.resetsAt = resetsAt
    self.status = status
    self.used = used
    self.limit = limit
    self.remaining = remaining
    self.unit = unit
  }
}

struct HarnessACPQuotaExceededData: Equatable, Sendable {
  let poolId: String?
  let meterId: String?
  let resetsAt: Date?
  let rateLimit: HarnessACPClaudeRateLimit?
}

struct HarnessACPQuotaPool: Equatable, Sendable {
  let poolId: String
  let label: String?
  let description: String?
  let state: HarnessQuotaPoolState?
  let meters: [HarnessACPQuotaMeter]
}

struct HarnessACPQuotaStatus: Equatable, Sendable {
  let pools: [HarnessACPQuotaPool]
}

extension HarnessACPDecode {
  private static let labelLimit = 80
  private static let currencyLimit = 16
  private static let unitLimit = 16

  static func usageUpdate(_ update: [String: HarnessJSONValue]) -> HarnessACPUsageUpdate? {
    var used: Int64?
    var size: Int64?
    if let rawUsed = update["used"]?.intValue, let rawSize = update["size"]?.intValue,
      rawUsed >= 0, rawSize > 0
    {
      used = rawUsed
      size = rawSize
    }
    let cost = update["cost"]?.objectValue.flatMap(decodeCost)
    let rateLimit = update["_meta"]?["_claude/rateLimit"]?.objectValue.flatMap(claudeRateLimit)
    guard used != nil || cost != nil || rateLimit != nil else { return nil }
    return HarnessACPUsageUpdate(used: used, size: size, cost: cost, claudeRateLimit: rateLimit)
  }

  private static func decodeCost(_ obj: [String: HarnessJSONValue]) -> HarnessACPCost? {
    guard let amount = obj["amount"]?.numberValue, amount >= 0,
      let currency = HarnessTextSanitizer.sanitizeOptionalTitle(
        obj["currency"]?.stringValue, limit: currencyLimit)
    else {
      return nil
    }
    return HarnessACPCost(amount: amount, currency: currency)
  }

  static func claudeRateLimit(_ obj: [String: HarnessJSONValue]) -> HarnessACPClaudeRateLimit? {
    let type = obj["rateLimitType"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    let status: HarnessQuotaWindowStatus?
    switch obj["status"]?.stringValue {
    case "allowed": status = .ok
    case "allowed_warning": status = .warning
    case "rejected": status = .exceeded
    default: status = nil
    }
    let utilization = obj["utilization"]?.numberValue.flatMap { $0 >= 0 ? $0 : nil }
    let resetsAt = obj["resetsAt"]?.numberValue.flatMap {
      $0 > 0 ? Date(timeIntervalSince1970: $0) : nil
    }
    guard type != nil || status != nil || utilization != nil || resetsAt != nil else { return nil }
    return HarnessACPClaudeRateLimit(
      rateLimitType: type, status: status, utilization: utilization, resetsAt: resetsAt)
  }

  static func quotaStatus(_ value: HarnessJSONValue?) -> HarnessACPQuotaStatus? {
    guard let rawPools = value?["pools"]?.arrayValue else { return nil }
    return HarnessACPQuotaStatus(pools: rawPools.compactMap(decodeQuotaPool))
  }

  private static func decodeQuotaPool(_ value: HarnessJSONValue) -> HarnessACPQuotaPool? {
    guard let obj = value.objectValue,
      let poolId = obj["poolId"]?.stringValue, !poolId.isEmpty,
      let rawMeters = obj["meters"]?.arrayValue
    else {
      return nil
    }
    let state: HarnessQuotaPoolState?
    switch obj["state"] {
    case nil, .null?: state = nil
    case .string("available")?: state = .available
    case .string("exhausted")?: state = .exhausted
    default: state = .unavailable
    }
    return HarnessACPQuotaPool(
      poolId: poolId,
      label: HarnessTextSanitizer.sanitizeOptionalTitle(
        obj["label"]?.stringValue, limit: labelLimit),
      description: HarnessTextSanitizer.sanitizeOptionalTitle(
        obj["description"]?.stringValue, limit: labelLimit),
      state: state,
      meters: rawMeters.compactMap(decodeQuotaMeter)
    )
  }

  private static func decodeQuotaMeter(_ value: HarnessJSONValue) -> HarnessACPQuotaMeter? {
    guard let obj = value.objectValue,
      let meterId = obj["meterId"]?.stringValue, !meterId.isEmpty
    else {
      return nil
    }
    let status: HarnessQuotaWindowStatus?
    switch obj["status"]?.stringValue {
    case "ok": status = .ok
    case "warning": status = .warning
    case "exceeded": status = .exceeded
    default: status = nil
    }
    let amount: (String) -> Double? = { key in
      obj[key]?.numberValue.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
    return HarnessACPQuotaMeter(
      meterId: meterId,
      label: HarnessTextSanitizer.sanitizeOptionalTitle(
        obj["label"]?.stringValue, limit: labelLimit),
      usedPercent: obj["usedPercent"]?.numberValue.flatMap { $0 >= 0 ? $0 : nil },
      window: obj["window"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 },
      resetsAt: obj["resetsAt"]?.stringValue.flatMap(rfc3339Date),
      status: status,
      used: amount("used"),
      limit: amount("limit"),
      remaining: amount("remaining"),
      unit: HarnessTextSanitizer.sanitizeOptionalTitle(obj["unit"]?.stringValue, limit: unitLimit)
    )
  }

  static func quotaExceededData(from data: HarnessJSONValue?) -> HarnessACPQuotaExceededData {
    let obj = data?.objectValue ?? [:]
    let nonEmpty: (String) -> String? = { key in
      obj[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }
    let rateLimit = obj["rateLimit"]?.objectValue.flatMap(claudeRateLimit)
    return HarnessACPQuotaExceededData(
      poolId: nonEmpty("poolId"),
      meterId: nonEmpty("meterId"),
      resetsAt: nonEmpty("resetsAt").flatMap(rfc3339Date) ?? rateLimit?.resetsAt,
      rateLimit: rateLimit
    )
  }

  static func rfc3339Date(_ raw: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: raw) { return date }
    let whole = ISO8601DateFormatter()
    whole.formatOptions = [.withInternetDateTime]
    return whole.date(from: raw)
  }
}
