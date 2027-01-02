import Foundation
import OrbeRemoteWire

extension MacConnection {
  static func open(
    to endpoint: Endpoint, key: DeviceKey, clock: SteadyClock
  ) -> MacConnection? {
    let connection = MacConnection(to: endpoint, key: key, clock: clock)
    connection?.open()
    return connection
  }

  func greet() async throws(UnreachableReason) -> HelloReply {
    do throws(SecuringFailure) { _ = try await secure() } catch { throw .noResponse }
    return try await ask(.hello)
  }

  func watchState() async throws(UnreachableReason) -> RemoteState { try await ask(.watchState) }

  private func ask<Reply: Decodable & Sendable>(
    _ verb: Verb
  ) async throws(UnreachableReason) -> Reply {
    do throws(CallFailure) { return try await call(verb, Nothing()) } catch { throw .noResponse }
  }
}

extension RegisteredMac {
  var endpoint: MacConnection.Endpoint {
    .init(host: host, port: port, macKey: macKey, secret: linkSecret)
  }
}
