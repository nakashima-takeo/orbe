import Darwin
import Network

public struct TailnetInterface: Sendable {
  // 同じ範囲のアドレスは、LAN のルーターも割り当てることができる。VPN のものだけを Tailscale とみなす。
  public static let tailscale = TailnetInterface(
    prefix: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0], on: "utun")

  public let isUp: @Sendable () -> Bool
  public let changes: @Sendable () -> AsyncStream<Void>

  public init(
    isUp: @escaping @Sendable () -> Bool, changes: @escaping @Sendable () -> AsyncStream<Void>
  ) {
    self.isUp = isUp
    self.changes = changes
  }

  public init(prefix: [UInt8], on interface: String) {
    self.init(
      isUp: { Self.hasAddress(startingWith: prefix, on: interface) }, changes: Self.pathChanges)
  }

  private static func hasAddress(startingWith prefix: [UInt8], on interface: String) -> Bool {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return false }
    defer { freeifaddrs(first) }
    var next = first
    while let entry = next?.pointee {
      next = entry.ifa_next
      guard String(cString: entry.ifa_name).hasPrefix(interface), let address = entry.ifa_addr,
        address.pointee.sa_family == sa_family_t(AF_INET6)
      else { continue }
      let ipv6 = UnsafeRawPointer(address).loadUnaligned(as: sockaddr_in6.self).sin6_addr
      let isInRange = withUnsafeBytes(of: ipv6) { bytes in bytes.starts(with: prefix) }
      if isInRange { return true }
    }
    return false
  }

  private static func pathChanges() -> AsyncStream<Void> {
    AsyncStream { continuation in
      let watching = Task {
        for await _ in NWPathMonitor().dropFirst() { continuation.yield() }
      }
      continuation.onTermination = { _ in watching.cancel() }
    }
  }
}
