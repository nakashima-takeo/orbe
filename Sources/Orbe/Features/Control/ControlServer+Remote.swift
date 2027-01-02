import Foundation
import OrbeRemoteWire

extension ControlServer {
  // 止められていた要求が、後から出した要求より後に実行されないように、前の接続を切ってから受け付ける。
  func attach(_ channel: RemoteChannel, of caller: RemoteCaller) {
    queue.sync {
      disconnect { $0 == caller.deviceKey }
      attach(channel, peer: .device(caller))
    }
  }

  func disconnectDevices() {
    queue.sync { disconnect { _ in true } }
  }

  func disconnect(deviceKey: Data, except kept: Connection? = nil) {
    queue.sync { disconnect(except: kept) { $0 == deviceKey } }
  }

  private func disconnect(except kept: Connection? = nil, where matches: (Data) -> Bool) {
    for conn in connections where conn !== kept {
      if let key = conn.peer.deviceKey, matches(key) { conn.disconnect() }
    }
  }

  func registerPush(caller: RemoteCaller, id: Any?, params: ControlParams, conn: Connection) {
    conn.answer(id: id) {
      do throws(ControlError) {
        let destination = try params.decoded(PushDestination.self)
        try self.requireRemoteAccess(for: .device(caller))
          .registerPush(destination, of: caller.deviceKey)
        return .success([:])
      } catch {
        return .failure(error)
      }
    }
  }

  func unregister(caller: RemoteCaller, id: Any?, params _: ControlParams, conn: Connection) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        do throws(ControlError) {
          let error = try self.requireRemoteAccess(for: .device(caller))
            .remove(caller.deviceKey, except: conn)
          let result: Result<Any, ControlError> =
            error.map { .failure(RemoteAccess.notSaved($0)) } ?? .success([:])
          self.queue.async {
            conn.respond(id: id, result: result)
            conn.closeAfterDelivery()
          }
        } catch {
          self.queue.async { conn.respond(id: id, result: .failure(error)) }
        }
      }
    }
  }

  @MainActor
  func requireRemoteAccess(for peer: ControlPeer) throws(ControlError) -> RemoteAccess {
    guard let remoteAccess else { throw Self.applicationTerminating }
    if case .device(let caller) = peer { try remoteAccess.check(caller) }
    return remoteAccess
  }

  static func object(_ value: some Encodable) -> Result<Any, ControlError> {
    Result { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
      .mapError { ControlError(code: -32000, message: "cannot encode the reply: \($0)") }
  }
}
