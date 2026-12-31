import Darwin
import Foundation
import OrbePaths
import OrbeRemoteWire
import os

final class Connection {
  private static let maxOutBytes = 8 << 20

  var peer: ControlPeer
  private let fd: Int32
  private weak var server: ControlServer?
  private let queue: DispatchQueue
  private var readSource: DispatchSourceRead?
  private var writeSource: DispatchSourceWrite?
  private var writeSourceActive = false
  private var framer = LineFramer(maxLineBytes: OrbePaths.ControlSocket.lineLimit)
  private var outBuffer = Data()
  private var outStart = 0
  private var receivedBytes = 0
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

  init(fd: Int32, peer: ControlPeer, server: ControlServer, queue: DispatchQueue) {
    self.fd = fd
    self.peer = peer
    self.server = server
    self.queue = queue
  }

  func resume() {
    let s = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    s.setEventHandler { [weak self] in self?.readAvailable() }
    s.setCancelHandler { [fd] in Darwin.close(fd) }
    readSource = s
    s.resume()
  }

  func close() {
    guard !closed else { return }
    closed = true
    if let w = writeSource {
      if !writeSourceActive { w.resume() }
      w.cancel()
      writeSource = nil
      writeSourceActive = false
    }
    readSource?.cancel()
    readSource = nil
    outBuffer.removeAll(keepingCapacity: false)
    outStart = 0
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

  private func readAvailable() {
    var tmp = [UInt8](repeating: 0, count: 4096)
    while true {
      let n = read(fd, &tmp, tmp.count)
      if n > 0 {
        receivedBytes += n
        if let limit = peer.receiveLimit, receivedBytes > limit {
          disconnect()
          return
        }
        switch framer.feed(Data(tmp[0..<n])) {
        case .overflow:
          disconnect()
          return
        case .lines(let lines):
          for line in lines {
            server?.handle(line: line, from: self)
            if closed { return }
          }
        }
        continue
      }
      if n == 0 {
        disconnect()
        return
      }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK { return }
      disconnect()
      return
    }
  }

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
    guard outBuffer.isEmpty, let watched = watchedState,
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
    let data = line + [0x0A]
    if outBuffer.count - outStart + data.count > Connection.maxOutBytes {
      disconnect()
      return
    }
    outBuffer.append(data)
    flush()
  }

  private func flush() {
    while outStart < outBuffer.count {
      let n = outBuffer.withUnsafeBytes { raw -> Int in
        let base = raw.bindMemory(to: UInt8.self).baseAddress!
        return Darwin.write(fd, base + outStart, outBuffer.count - outStart)
      }
      if n > 0 {
        outStart += n
        continue
      }
      if n < 0 && errno == EINTR { continue }
      if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        if outStart >= outBuffer.count - outStart {
          outBuffer.removeSubrange(outBuffer.startIndex..<(outBuffer.startIndex + outStart))
          outStart = 0
        }
        resumeWriteSource()
        return
      }
      disconnect()
      return
    }
    outBuffer.removeAll(keepingCapacity: false)
    outStart = 0
    suspendWriteSource()
    sendStateChange()
  }

  private func resumeWriteSource() {
    if writeSource == nil {
      let w = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
      w.setEventHandler { [weak self] in self?.flush() }
      writeSource = w
    }
    if !writeSourceActive {
      writeSource?.resume()
      writeSourceActive = true
    }
  }

  private func suspendWriteSource() {
    if writeSourceActive {
      writeSource?.suspend()
      writeSourceActive = false
    }
  }
}
