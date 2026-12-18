import Foundation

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
