import Darwin
import Foundation
import OrbeRemoteWire

extension ControlServer {
  private static let authenticationTimeout: TimeInterval = 10
  private static let maxUnauthenticated = 16
  private static let maxConnectionsPerDevice = 4

  func startAccepting(from listener: RemoteListener, peers: TailnetAddress.Range, clock: TimerClock)
  {
    listener.start(on: queue) { [weak self] descriptor, address in
      guard let self, peers.contains(address), hasRoomForUnauthenticated else {
        Darwin.close(descriptor)
        return
      }
      guard let conn = attach(fd: descriptor, peer: .unauthenticated(nil)) else { return }
      _ = clock.schedule(clock.now() + Self.authenticationTimeout, queue) { [weak conn] in
        guard let conn, case .unauthenticated = conn.peer else { return }
        conn.disconnect()
      }
    }
  }

  func close(_ listener: RemoteListener) {
    queue.sync {
      listener.stop()
      disconnect { peer in
        if case .controlSocket = peer { false } else { true }
      }
    }
    listener.waitUntilClosed()
  }

  func disconnect(deviceKey: Data) {
    queue.sync { disconnect { $0.isDevice(deviceKey) } }
  }

  private func disconnect(where matches: (ControlPeer) -> Bool) {
    for conn in connections where matches(conn.peer) { conn.disconnect() }
  }

  private var hasRoomForUnauthenticated: Bool {
    let waiting = connections.filter { conn in
      if case .unauthenticated = conn.peer { true } else { false }
    }
    return waiting.count < Self.maxUnauthenticated
  }

  func register(id: Any?, params: ControlParams, conn: Connection) {
    decide(id: id, params: params, conn: conn) { access, request throws(ControlError) in
      try access.register(request)
    } then: { _ in
      .success([:])
    }
  }

  func hello(id: Any?, params: ControlParams, conn: Connection) {
    decide(id: id, params: params, conn: conn) { access, request throws(ControlError) in
      try access.greet(request)
    } then: { greeting in
      if case .unauthenticated = conn.peer { conn.peer = .unauthenticated(greeting.challenge) }
      return Self.object(greeting.reply)
    }
  }

  func authenticate(id: Any?, params: ControlParams, conn: Connection) {
    guard case .unauthenticated(let challenge?) = conn.peer else {
      conn.respond(id: id, result: .failure(ControlError(.notAuthenticated)))
      return
    }
    conn.peer = .unauthenticated(nil)
    decide(id: id, params: params, conn: conn) { access, request throws(ControlError) in
      try access.authenticate(request, answering: challenge)
    } then: { [self] reply in
      conn.peer = .device(key: challenge.deviceKey)
      let own = connections.filter { $0.peer.isDevice(challenge.deviceKey) }
      for oldest in own.dropLast(Self.maxConnectionsPerDevice) { oldest.disconnect() }
      return Self.object(reply)
    }
  }

  func registerPush(deviceKey: Data, id: Any?, params: ControlParams, conn: Connection) {
    decide(id: id, params: params, conn: conn) { access, destination throws(ControlError) in
      try access.registerPush(destination, of: deviceKey)
    } then: { _ in
      .success([:])
    }
  }

  func unregister(deviceKey: Data, id: Any?, params _: ControlParams, conn: Connection) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        do throws(ControlError) {
          try self.requireRemoteAccess(for: .device(key: deviceKey)).remove(deviceKey) { error in
            let result: Result<Any, ControlError> =
              error.map { .failure(RemoteAccess.notSaved($0)) } ?? .success([:])
            self.queue.sync { conn.respond(id: id, result: result) }
          }
        } catch {
          self.queue.async { conn.respond(id: id, result: .failure(error)) }
        }
      }
    }
  }

  private func decide<Request: Decodable, Decision>(
    id: Any?, params: ControlParams, conn: Connection,
    by decision:
      @escaping @MainActor (RemoteAccess, Request) throws(ControlError) -> Decision,
    then reply: @escaping (Decision) -> Result<Any, ControlError>
  ) {
    let request: Request
    do throws(ControlError) {
      request = try params.decoded(Request.self)
    } catch {
      conn.respond(id: id, result: .failure(error))
      return
    }
    let peer = conn.peer
    DispatchQueue.main.async {
      let result = MainActor.assumeIsolated {
        Result { () throws(ControlError) in
          try decision(self.requireRemoteAccess(for: peer), request)
        }
      }
      self.queue.async { conn.respond(id: id, result: result.flatMap(reply)) }
    }
  }

  @MainActor
  func requireRemoteAccess(for peer: ControlPeer) throws(ControlError) -> RemoteAccess {
    guard let remoteAccess else { throw Self.applicationTerminating }
    if case .device(let key) = peer, !remoteAccess.accepts(key) {
      throw ControlError(.notRegistered)
    }
    return remoteAccess
  }

  static func object(_ value: some Encodable) -> Result<Any, ControlError> {
    Result { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
      .mapError { ControlError(code: -32000, message: "cannot encode the reply: \($0)") }
  }
}
