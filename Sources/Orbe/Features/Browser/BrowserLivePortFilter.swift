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

  /// 監視対象 worktree ルートとして適格かを判定する（`/`・ホームディレクトリ `~`・`~/.git` 集約結果を除外する）。
  static func isEligibleWorktreeRoot(
    _ root: String,
    homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
  ) -> Bool {
    guard !root.isEmpty else { return false }
    let normalizedRoot = GitWorktreeRoot.normalizedPath(root)
    guard !normalizedRoot.isEmpty, normalizedRoot != "/" else { return false }
    let normalizedHome = GitWorktreeRoot.normalizedPath(homeDirectory)
    if !normalizedHome.isEmpty, normalizedRoot == normalizedHome {
      return false
    }
    return true
  }

  /// `libproc` の TCP LISTEN ソケットをループバック接続先とバインド種別（特定／ワイルドカード）へ分類する。
  /// XNU の IPv4-mapped `AF_INET6`（`vflag == INI_IPV4`）を誤分類しないよう `vflag` を優先し、`family` は `vflag == 0` のフォールバックに限る。
  static func classifySocket(
    family: Int32,
    vflag: UInt8,
    ipv4: in_addr,
    ipv6: in6_addr
  ) -> [BrowserLiveSocketBinding] {
    let hasIPv6 = (vflag & UInt8(INI_IPV6)) != 0 || (vflag == 0 && family == AF_INET6)
    let hasIPv4 = (vflag & UInt8(INI_IPV4)) != 0 || (vflag == 0 && family == AF_INET)
    if hasIPv6 {
      return classifyIPv6(ipv6, dualStack: hasIPv4)
    }
    if hasIPv4 {
      return classifyIPv4(ipv4)
    }
    return []
  }

  /// カーネルの特定バインド優先（ポートシャドウイング）を反映して、グループの実到達アドレス集合を求める。
  static func filterShadowedAddresses(
    _ bindings: [BrowserLiveSocketBinding],
    groupHasSpecificIPv6: Bool,
    groupHasSpecificIPv4: Bool,
    groupPIDs: Set<pid_t>,
    ownership: BrowserLivePortOwnership
  ) -> [BrowserLiveProbeAddress] {
    let shadowIPv6 = !groupHasSpecificIPv6 && ownership.hasOtherSpecificIPv6(excluding: groupPIDs)
    let shadowIPv4 = !groupHasSpecificIPv4 && ownership.hasOtherSpecificIPv4(excluding: groupPIDs)
    var addresses: [BrowserLiveProbeAddress] = []
    addresses.reserveCapacity(bindings.count)
    for binding in bindings {
      if shadowIPv6 && binding.address == .ipv6("::1") { continue }
      if shadowIPv4 && binding.address == .ipv4("127.0.0.1") { continue }
      addresses.append(binding.address)
    }
    return deduplicatedAddresses(addresses)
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

  /// 別プロセスの同ポート占有を考慮した表示ホストを確定する。
  /// 片側ループバックのみ到達可能で別 PID が反対側を持つ場合は競合しないリテラル IP（`"127.0.0.1"` / `"::1"`）を返す。
  static func resolveDisplayHost(
    for reachableAddresses: [BrowserLiveProbeAddress],
    groupPIDs: Set<pid_t>,
    ownership: BrowserLivePortOwnership
  ) -> String? {
    guard !reachableAddresses.isEmpty else { return nil }
    let hasStandardIPv4 = reachableAddresses.contains(.ipv4("127.0.0.1"))
    let hasStandardIPv6 = reachableAddresses.contains(.ipv6("::1"))
    if hasStandardIPv4 && !hasStandardIPv6 && ownership.hasOtherAnyIPv6(excluding: groupPIDs) {
      return "127.0.0.1"
    }
    if hasStandardIPv6 && !hasStandardIPv4 && ownership.hasOtherAnyIPv4(excluding: groupPIDs) {
      return "::1"
    }
    return displayHost(for: reachableAddresses)
  }

  /// ホスト表記が標準ループバック（`localhost` / `127.0.0.1` / `::1`）に該当するかを返す。
  static func isStandardLoopbackHost(_ host: String) -> Bool {
    let canonical = BrowserURLInput.normalizeDomain(host)
    return canonical == "localhost" || canonical == "127.0.0.1" || canonical == "::1"
  }

  /// 個体キー用の不変基底ホストを返す（標準ループバックは `"localhost"`、非標準ループバックは正規化済み実 IP）。
  static func baseHost(for displayHost: String) -> String {
    let canonical = BrowserURLInput.normalizeDomain(displayHost)
    return isStandardLoopbackHost(canonical) ? "localhost" : canonical
  }

  /// 正規化済みホスト文字列が `displayHost` の表すループバック先と一致するかを返す。
  static func matchesDisplayHost(_ normalizedHost: String, displayHost: String) -> Bool {
    let canonicalHost = BrowserURLInput.normalizeDomain(normalizedHost)
    let canonicalDisplay = BrowserURLInput.normalizeDomain(displayHost)
    guard !canonicalHost.isEmpty, !canonicalDisplay.isEmpty else { return false }
    if canonicalDisplay == "localhost" {
      return canonicalHost == "localhost" || canonicalHost == "127.0.0.1"
        || canonicalHost == "::1"
    }
    return canonicalHost == canonicalDisplay
  }

  /// IPv6 リテラルは RFC 3986 / HTTP `Host` 仕様に従い `[...]` で囲んだホスト表記を返す。
  static func authorityHost(for displayHost: String) -> String {
    guard displayHost.contains(":") else { return displayHost }
    if displayHost.hasPrefix("[") && displayHost.hasSuffix("]") {
      return displayHost
    }
    return "[\(displayHost)]"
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
    components.host = authorityHost(for: displayHost)
    components.port = Int(port)
    components.path = "/"
    return components.url
  }

  static func hostPortLabel(displayHost: String, port: UInt16) -> String {
    "\(authorityHost(for: displayHost)):\(port)"
  }

  static func worktreeLabel(for worktreeRoot: String) -> String {
    let rawName = (worktreeRoot as NSString).lastPathComponent
    if rawName.isEmpty || rawName == "/" {
      return BrowserTabDisplay.sanitizeTitle(worktreeRoot)
    }
    let sanitized = BrowserTabDisplay.sanitizeTitle(rawName)
    return sanitized.isEmpty ? BrowserTabDisplay.sanitizeTitle(worktreeRoot) : sanitized
  }

  private static func classifyIPv6(
    _ ipv6: in6_addr,
    dualStack: Bool
  ) -> [BrowserLiveSocketBinding] {
    let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
    guard bytes.count == 16 else { return [] }
    if bytes.allSatisfy({ $0 == 0 }) {
      return dualStack
        ? [.wildcard(.ipv6("::1")), .wildcard(.ipv4("127.0.0.1"))]
        : [.wildcard(.ipv6("::1"))]
    }
    if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
      return [.specific(.ipv6("::1"))]
    }
    let isIPv4Mapped =
      bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xFF && bytes[11] == 0xFF
    if isIPv4Mapped {
      if bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 0 {
        return [.wildcard(.ipv4("127.0.0.1"))]
      }
      if bytes[12] == 127 {
        return [.specific(.ipv4("\(bytes[12]).\(bytes[13]).\(bytes[14]).\(bytes[15])"))]
      }
    }
    return []
  }

  private static func classifyIPv4(_ ipv4: in_addr) -> [BrowserLiveSocketBinding] {
    let addr = UInt32(bigEndian: ipv4.s_addr)
    if addr == 0 {
      return [.wildcard(.ipv4("127.0.0.1"))]
    }
    if (addr & 0xFF00_0000) == 0x7F00_0000 {
      let b0 = (addr >> 24) & 0xFF
      let b1 = (addr >> 16) & 0xFF
      let b2 = (addr >> 8) & 0xFF
      let b3 = addr & 0xFF
      return [.specific(.ipv4("\(b0).\(b1).\(b2).\(b3)"))]
    }
    return []
  }
}
