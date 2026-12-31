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
    return sequence(first: first, next: { $0?.pointee.ifa_next })
      .compactMap { $0?.pointee }
      .filter { String(cString: $0.ifa_name).hasPrefix(interface) }
      .compactMap(\.ifa_addr)
      .filter { $0.pointee.sa_family == sa_family_t(AF_INET6) }
      .map { UnsafeRawPointer($0).loadUnaligned(as: sockaddr_in6.self).sin6_addr }
      .contains { address in withUnsafeBytes(of: address) { $0.starts(with: prefix) } }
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
