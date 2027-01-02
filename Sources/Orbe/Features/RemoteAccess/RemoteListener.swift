import Darwin
import Foundation

final class RemoteListener {
  let address: TailnetAddress
  let port: UInt16
  private let descriptor: Int32
  private var source: DispatchSourceRead?
  private let queue = DispatchQueue(label: "dev.orbe.remote.listener")
  private let closed = DispatchGroup()

  init(address: TailnetAddress, port: UInt16, reusesAddress: Bool) throws(POSIXError) {
    self.address = address
    self.port = port
    descriptor = socket(AF_INET6, SOCK_STREAM, 0)
    try Self.check(descriptor)
    do throws(POSIXError) {
      try Self.check(fcntl(descriptor, F_SETFD, FD_CLOEXEC))
      try Self.check(fcntl(descriptor, F_SETFL, O_NONBLOCK))
      // 次の 2 つは、受け付けたソケットにも引き継がれる。
      try Self.enable(SO_NOSIGPIPE, at: SOL_SOCKET, on: descriptor)
      try Self.enable(TCP_NODELAY, at: IPPROTO_TCP, on: descriptor)
      if reusesAddress { try Self.enable(SO_REUSEADDR, at: SOL_SOCKET, on: descriptor) }
      var name = sockaddr_in6()
      name.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      name.sin6_family = sa_family_t(AF_INET6)
      name.sin6_port = port.bigEndian
      name.sin6_addr = address.value
      try Self.check(Self.withSocketAddress(&name) { bind(descriptor, $0, $1.pointee) })
      try Self.check(listen(descriptor, SOMAXCONN))
    } catch {
      Darwin.close(descriptor)
      throw error
    }
  }

  func start(from peers: TailnetAddress.Range, accepted: @escaping (Int32) -> Void) {
    let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
    source.setEventHandler { [descriptor] in
      var peer = sockaddr_in6()
      let connection = Self.withSocketAddress(&peer) { accept(descriptor, $0, $1) }
      guard connection >= 0 else { return }
      guard peers.contains(TailnetAddress(peer.sin6_addr)),
        fcntl(connection, F_SETFD, FD_CLOEXEC) >= 0
      else {
        Darwin.close(connection)
        return
      }
      accepted(connection)
    }
    closed.enter()
    source.setCancelHandler { [descriptor, closed] in
      Darwin.close(descriptor)
      closed.leave()
    }
    self.source = source
    source.resume()
  }

  func close() {
    source?.cancel()
    closed.wait()
  }

  private static func withSocketAddress(
    _ name: inout sockaddr_in6,
    _ body: (UnsafeMutablePointer<sockaddr>, UnsafeMutablePointer<socklen_t>) -> Int32
  ) -> Int32 {
    var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
    return withUnsafeMutablePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, &length) }
    }
  }

  private static func enable(
    _ option: Int32, at level: Int32, on descriptor: Int32
  ) throws(POSIXError) {
    var value: Int32 = 1
    try check(
      setsockopt(descriptor, level, option, &value, socklen_t(MemoryLayout<Int32>.size)))
  }

  private static func check(_ result: Int32) throws(POSIXError) {
    guard result >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
  }
}
