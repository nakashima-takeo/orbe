import Foundation
import OrbeRemoteWire

extension ControlServer {
  func watchState(id: Any?, params _: ControlParams, conn: Connection) {
    conn.isWatchingState = true
    updateRemoteStateWatched()
    let peer = conn.peer
    DispatchQueue.main.async {
      let state = Result { () throws(ControlError) in
        let state = try self.requireTarget(for: peer).controlRemoteState()
        return peer.isDevice ? self.addStarts(to: state) : state
      }
      self.queue.async {
        switch state {
        case .success(let state): conn.startWatching(id: id, from: state)
        case .failure(let error): conn.respond(id: id, result: .failure(error))
        }
      }
    }
  }

  func remoteStateDidChange() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard isRemoteStateWatched.withLock({ $0 }), !isRemoteStateScheduled else { return }
    isRemoteStateScheduled = true
    DispatchQueue.main.async {
      self.isRemoteStateScheduled = false
      guard let state = self.target?.controlRemoteState() else { return }
      let deviceState = self.addStarts(to: state)
      self.queue.async {
        for conn in self.connections { conn.publish(conn.peer.isDevice ? deviceState : state) }
      }
    }
  }

  private func addStarts(to state: RemoteState) -> RemoteState {
    MainActor.assumeIsolated { remoteAccess?.requestLog.addStarts(to: state) } ?? state
  }

  func updateRemoteStateWatched() {
    dispatchPrecondition(condition: .onQueue(queue))
    let isWatched = connections.contains(where: \.isWatchingState)
    isRemoteStateWatched.withLock { $0 = isWatched }
  }
}

struct StateChangedNotification: Encodable {
  let jsonrpc = "2.0"
  let method = "state_changed"
  let params: RemoteStateChange
}
