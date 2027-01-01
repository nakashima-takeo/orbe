import Foundation
import OrbePaths
import OrbeRemoteWire
import os

final class Connection: ControlChannelOwner {
  let queue: DispatchQueue
  private(set) var peer: ControlPeer
  private let channel: any ControlChannel
  private weak var server: ControlServer?
  private var framer = LineFramer(maxLineBytes: OrbePaths.ControlSocket.lineLimit)
  private var closed = false
  private let peerLeft = OSAllocatedUnfairLock(initialState: false)
  var hasPeerLeft: Bool { peerLeft.withLock { $0 } }

  private struct PendingWait {
    let id: Any?
    let purpose: WaitPurpose
    let gen: Int
  }
  private var pending: [PendingWait] = []
  private var waitGen = 0
  private var tasks: [UUID: Task<Void, Never>] = [:]

  private struct WatchedState {
    var sent: RemoteState
    var latest: RemoteState
  }
  var isWatchingState = false
  private var watchedState: WatchedState?

  init(
    channel: any ControlChannel, peer: ControlPeer, server: ControlServer, queue: DispatchQueue
  ) {
    self.channel = channel
    self.peer = peer
    self.server = server
    self.queue = queue
  }

  func resume() { channel.open(for: self) }

  func close() {
    guard !closed else { return }
    closed = true
    channel.close()
    pending.removeAll()
    tasks.values.forEach { $0.cancel() }
    tasks.removeAll()
    watchedState = nil
  }

  func disconnect() {
    peerLeft.withLock { $0 = true }
    server?.remove(self)
    close()
  }

  func closeAfterDelivery() { channel.closeAfterDelivery() }

  func channelDidReceive(_ bytes: Data, validUntil: ContinuousClock.Instant?) {
    guard !closed else { return }
    if let validUntil { peer = peer.sending(until: validUntil) }
    switch framer.feed(bytes) {
    case .overflow: disconnect()
    case .lines(let lines):
      for line in lines {
        server?.handle(line: line, from: self)
        if closed { return }
      }
    }
  }

  func channelDidDeliver() { sendStateChange() }

  func channelDidClose() { disconnect() }

  func respond(id: Any?, result: Result<Any, ControlError>, seq: Int? = nil) {
    var msg: [String: Any] = ["jsonrpc": "2.0", "id": id ?? NSNull()]
    switch result {
    case .success(let value):
      if var dict = value as? [String: Any] {
        if let seq = seq ?? server?.latestSeq { dict["seq"] = seq }
        msg["result"] = dict
      } else {
        msg["result"] = value
      }
    case .failure(let err): msg["error"] = ["code": err.code, "message": err.message]
    }
    write(msg)
  }

  func answer(id: Any?, _ body: @escaping @MainActor () async -> Result<Any, ControlError>) {
    let key = UUID()
    tasks[key] = Task { @MainActor in
      let result = await body()
      self.queue.async {
        self.tasks[key] = nil
        self.respond(id: id, result: result)
      }
    }
  }

  func waitForEvent(id: Any?, purpose: WaitPurpose, after: Int?, timeoutMs: Int) {
    if let after, let server {
      switch server.replay(after: after, where: purpose.matches) {
      case .match(let record):
        return respond(id: id, result: purpose.reply(record), seq: record.seq)
      case .future:
        return respond(
          id: id,
          result: .failure(ControlError(code: -32602, message: "after is beyond the latest seq")))
      case .evicted:
        return respond(
          id: id, result: .failure(ControlError(code: -32006, message: "event history evicted")))
      case .none:
        break
      }
    }
    arm(id: id, purpose: purpose, timeoutMs: timeoutMs)
  }

  func arm(id: Any?, purpose: WaitPurpose, timeoutMs: Int) {
    waitGen += 1
    let gen = waitGen
    pending.append(PendingWait(id: id, purpose: purpose, gen: gen))
    queue.asyncAfter(deadline: .now() + .milliseconds(timeoutMs)) { [weak self] in
      guard let self, let index = self.pending.firstIndex(where: { $0.gen == gen }) else { return }
      let wait = self.pending.remove(at: index)
      self.respond(id: wait.id, result: .success(wait.purpose.timedOut))
    }
  }

  func deliver(_ record: ControlEventRecord) {
    guard !pending.isEmpty else { return }
    let fired = pending.filter { $0.purpose.matches(record.event) }
    guard !fired.isEmpty else { return }
    pending.removeAll { $0.purpose.matches(record.event) }
    for wait in fired {
      respond(id: wait.id, result: wait.purpose.reply(record), seq: record.seq)
    }
  }

  func startWatching(id: Any?, from state: RemoteState) {
    watchedState = WatchedState(sent: state, latest: state)
    respond(id: id, result: ControlServer.object(state))
  }

  func publish(_ state: RemoteState) {
    guard watchedState != nil else { return }
    watchedState?.latest = state
    sendStateChange()
  }

  private func sendStateChange() {
    guard channel.isDelivered, let watched = watchedState,
      let change = watched.latest.change(from: watched.sent),
      let line = try? JSONEncoder().encode(StateChangedNotification(params: change))
    else { return }
    watchedState?.sent = watched.latest
    write(line: line)
  }

  private func write(_ obj: [String: Any]) {
    guard let line = try? JSONSerialization.data(withJSONObject: obj) else { return }
    write(line: line)
  }

  private func write(line: Data) {
    guard !closed else { return }
    channel.send(line + [0x0A])
  }
}
