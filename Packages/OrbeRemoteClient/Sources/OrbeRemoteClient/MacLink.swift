import Foundation
import Observation
import OrbeRemoteWire

@MainActor @Observable
public final class MacLink: Identifiable {
  public enum Status: Equatable, Sendable {
    case connecting
    case connected
    case unreachable(UnreachableReason)
  }

  public private(set) var mac: RegisteredMac
  public private(set) var status = Status.connecting
  public private(set) var state: RemoteState?

  public nonisolated let id: UUID

  public init(
    _ mac: RegisteredMac, key: DeviceKey, tailnet: TailnetInterface = .tailscale,
    clock: any Clock<Duration> = ContinuousClock(), date: @escaping () -> Date = { Date() }
  ) {
    self.mac = mac
    id = mac.id
  }

  public static func register(
    _ info: RegistrationInfo, deviceName: String, key: DeviceKey,
    tailnet: TailnetInterface = .tailscale, clock: any Clock<Duration> = ContinuousClock(),
    date: @escaping () -> Date = { Date() }
  ) async throws(RegistrationFailure) -> MacLink {
    fatalError("unimplemented")
  }

  public func resume() { fatalError("unimplemented") }

  public func suspend() { fatalError("unimplemented") }

  public func close() { fatalError("unimplemented") }

  public func unregister() async -> Bool { fatalError("unimplemented") }

  public func date(of timestamp: RemoteTimestamp) -> Date { fatalError("unimplemented") }
}
