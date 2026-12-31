public struct TailnetInterface: Sendable {
  public static let tailscale = TailnetInterface(prefix: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])

  public let isUp: @Sendable () -> Bool
  public let changes: @Sendable () -> AsyncStream<Void>

  public init(
    isUp: @escaping @Sendable () -> Bool, changes: @escaping @Sendable () -> AsyncStream<Void>
  ) {
    self.isUp = isUp
    self.changes = changes
  }

  public init(prefix: [UInt8]) {
    fatalError("unimplemented")
  }
}
