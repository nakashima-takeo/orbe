import Darwin
import Foundation

/// 既知非 HTTP ポート除外・デュアルスタック対応ループバック分類・表示 URL／ラベル生成の純粋ロジック。
enum BrowserLivePortFilter {
  /// プローブ前に除外する既知非 HTTP ポート集合。
  static let excludedPorts: Set<UInt16> = [
    // DB
    1433, 1521, 3306, 5432, 5433, 5984, 9042, 26257, 27017, 27018, 33060,
    // Cache / Broker / Queue
    1883, 4222, 5672, 6379, 6380, 9092, 11211, 26379,
    // Infra / Mail / Remote
    21, 22, 23, 25, 53, 110, 143, 389, 445, 465, 587, 636, 873, 993, 995, 1025,
    // Dev Debugger / RPC
    9222, 9229, 50051,
  ]

  static func isExcludedPort(_ port: UInt16) -> Bool {
    port == 0 || excludedPorts.contains(port)
  }

  /// `libproc` の TCP LISTEN ソケットをループバック接続先へ分類する。
  /// デュアルスタック（`INI_IPV4 | INI_IPV6`）の見落としを防ぐため IPv6 を優先して読む。
  static func classifySocket(
    family: Int32,
    vflag: UInt8,
    ipv4: in_addr,
    ipv6: in6_addr
  ) -> [BrowserLiveProbeAddress] {
    let hasIPv6 = (vflag & UInt8(INI_IPV6)) != 0 || family == AF_INET6
    let hasIPv4 = (vflag & UInt8(INI_IPV4)) != 0
    if hasIPv6 {
      return classifyIPv6(ipv6, dualStack: hasIPv4)
    }
    if hasIPv4 {
      return classifyIPv4(ipv4)
    }
    return []
  }

  /// 順序を保ってプローブアドレスを重複排除する。
  static func deduplicatedAddresses(
    _ addresses: [BrowserLiveProbeAddress]
  ) -> [BrowserLiveProbeAddress] {
    var seen: Set<BrowserLiveProbeAddress> = []
    var result: [BrowserLiveProbeAddress] = []
    result.reserveCapacity(addresses.count)
    for address in addresses where seen.insert(address).inserted {
      result.append(address)
    }
    return result
  }

  /// 標準ループバック（`127.0.0.1` / `::1`）を含めば `"localhost"`、非標準のみなら最小の IPv4 表記を返す。
  static func displayHost(for addresses: [BrowserLiveProbeAddress]) -> String? {
    guard !addresses.isEmpty else { return nil }
    if addresses.contains(where: \.isStandardLoopback) {
      return "localhost"
    }
    return addresses.map(\.hostString).min()
  }

  /// 正規化済みホスト文字列が `displayHost` の表すループバック先と一致するかを返す。
  static func matchesDisplayHost(_ normalizedHost: String, displayHost: String) -> Bool {
    let canonicalDisplay = displayHost.lowercased()
    if canonicalDisplay == "localhost" {
      return normalizedHost == "localhost" || normalizedHost == "127.0.0.1"
        || normalizedHost == "::1"
    }
    return normalizedHost == canonicalDisplay
  }

  /// `inet_pton` でアドレスが真のループバック範囲（`127.0.0.0/8` または `::1`）に収まるかを検証する。
  static func isLoopbackAddress(_ address: BrowserLiveProbeAddress) -> Bool {
    switch address {
    case .ipv4(let host):
      var addr = in_addr()
      guard host.withCString({ inet_pton(AF_INET, $0, &addr) }) == 1 else { return false }
      return (UInt32(bigEndian: addr.s_addr) & 0xFF00_0000) == 0x7F00_0000
    case .ipv6(let host):
      var addr = in6_addr()
      guard host.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else { return false }
      return withUnsafeBytes(of: &addr) { raw in
        raw.count == 16 && raw[0..<15].allSatisfy { $0 == 0 } && raw[15] == 1
      }
    }
  }

  static func serverURL(displayHost: String, port: UInt16) -> URL? {
    guard !displayHost.isEmpty, port > 0 else { return nil }
    var components = URLComponents()
    components.scheme = "http"
    components.host = displayHost
    components.port = Int(port)
    components.path = "/"
    return components.url
  }

  static func hostPortLabel(displayHost: String, port: UInt16) -> String {
    "\(displayHost):\(port)"
  }

  static func worktreeLabel(for worktreeRoot: String) -> String {
    let rawName = (worktreeRoot as NSString).lastPathComponent
    if rawName.isEmpty || rawName == "/" {
      return BrowserTabDisplay.sanitizeTitle(worktreeRoot)
    }
    let sanitized = BrowserTabDisplay.sanitizeTitle(rawName)
    return sanitized.isEmpty ? worktreeRoot : sanitized
  }

  private static func classifyIPv6(
    _ ipv6: in6_addr,
    dualStack: Bool
  ) -> [BrowserLiveProbeAddress] {
    let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
    guard bytes.count == 16 else { return [] }
    if bytes.allSatisfy({ $0 == 0 }) {
      return dualStack ? [.ipv6("::1"), .ipv4("127.0.0.1")] : [.ipv6("::1")]
    }
    if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
      return [.ipv6("::1")]
    }
    let isIPv4Mapped =
      bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
    if isIPv4Mapped {
      if bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 0 {
        return [.ipv4("127.0.0.1")]
      }
      if bytes[12] == 127 {
        return [.ipv4("\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])")]
      }
    }
    return []
  }

  private static func classifyIPv4(_ ipv4: in_addr) -> [BrowserLiveProbeAddress] {
    let addr = UInt32(bigEndian: ipv4.s_addr)
    if addr == 0 {
      return [.ipv4("127.0.0.1")]
    }
    if (addr & 0xFF00_0000) == 0x7F00_0000 {
      let b0 = (addr >> 24) & 0xFF
      let b1 = (addr >> 16) & 0xFF
      let b2 = (addr >> 8) & 0xFF
      let b3 = addr & 0xFF
      return [.ipv4("\(b0).\(b1).\(b2).\(b3)")]
    }
    return []
  }
}
