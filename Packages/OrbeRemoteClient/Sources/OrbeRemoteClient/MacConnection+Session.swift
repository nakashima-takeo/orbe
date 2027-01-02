import Foundation
import OrbeRemoteWire

extension MacConnection {
  static func open(
    to destination: Destination, key: DeviceKey, clock: SteadyClock
  ) -> MacConnection? {
    let connection = MacConnection(to: destination, key: key, clock: clock)
    connection?.open()
    return connection
  }

  func greet() async throws(UnreachableReason) -> HelloReply {
    do throws(SecuringFailure) { _ = try await secure() } catch {
      throw error.reason(connectingTo: destination.endpoint)
    }
    return try await ask(.hello)
  }

  func watchState() async throws(UnreachableReason) -> RemoteState { try await ask(.watchState) }

  private func ask<Reply: Decodable & Sendable>(
    _ verb: Verb
  ) async throws(UnreachableReason) -> Reply {
    do throws(CallFailure) { return try await call(verb, Nothing()) } catch { throw .noResponse }
  }
}

extension MacConnection.SecuringFailure {
  var isRefusal: Bool {
    switch self {
    case .notListening, .turnedAway, .unreachable(.notRegistered): true
    case .unreachable, .lost: false
    }
  }

  func reason(connectingTo endpoint: RemoteEndpoint) -> UnreachableReason {
    switch (self, endpoint) {
    case (.unreachable(let reason), _): reason
    case (.notListening, _), (.turnedAway, .tailscale): .macUnreachable
    case (.turnedAway, .relay), (.lost, _): .noResponse
    }
  }
}

extension RemoteEndpoint {
  var unreachableReason: UnreachableReason {
    switch self {
    case .tailscale: .macUnreachable
    case .relay: .relayUnreachable
    }
  }

  func canBeTried(on tailnet: TailnetInterface) -> Bool {
    switch self {
    case .tailscale: tailnet.isUp()
    case .relay: true
    }
  }
}

extension RegisteredMac {
  var destination: MacConnection.Destination {
    .init(endpoint: endpoint, macKey: macKey, secret: linkSecret)
  }
}
