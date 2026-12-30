import Darwin
import Foundation
import OrbePaths
import os

final class ControlServer {
  nonisolated(unsafe) static let shared = ControlServer(stateDir: StateDir.base())

  weak var target: ControlTarget?
  var jobs: JobRunner?
  var onQuitForUpdate: (_ onDecision: @escaping (Bool) -> Void) -> Void = { $0(false) }

  let queue = DispatchQueue(label: "dev.orbe.control")
  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private let listenerClosed = DispatchGroup()
  private var ownedSocketID: OrbePaths.SocketFileID?
  private var connections: Set<Connection> = []
  private var history = EventHistory(capacity: EventHistory.retainedRecords)
  private let stateDir: URL?
  private let listeningSocket: OrbePaths.ControlSocket?
  private let activeSocket = OSAllocatedUnfairLock<OrbePaths.ControlSocket?>(initialState: nil)

  var configuredSocketPath: String { listeningSocket?.path ?? "" }

  var socketPath: String {
    guard let active = activeSocket.withLock({ $0 }), active.isCurrent else { return "" }
    return active.path
  }

  init(stateDir: URL?) {
    self.stateDir = stateDir
    listeningSocket = stateDir.flatMap { OrbePaths.listeningSocket(in: $0) }
    if let stateDir, listeningSocket == nil {
      NSLog("%@", "[control] socket path unavailable, control API disabled for \(stateDir.path)")
    }
  }

  func prepareSocket() {
    queue.sync { self.bindAndListenIfNeeded() }
  }

  func start(target: ControlTarget) {
    self.target = target
    queue.async {
      self.bindAndListenIfNeeded()
      self.resumeAcceptIfNeeded()
    }
  }

  func stop() {
    target = nil
    jobs = nil
    queue.sync {
      activeSocket.withLock { $0 = nil }
      if let acceptSource {
        acceptSource.cancel()
        self.acceptSource = nil
      } else if listenFD >= 0 {
        Darwin.close(listenFD)
      }
      connections.forEach { $0.close() }
      connections.removeAll()
      listenFD = -1
      let owned = ownedSocketID
      ownedSocketID = nil
      unlinkOwnedSocket(owned)
    }
    listenerClosed.wait()
  }

  func emit(_ event: ControlEvent) {
    queue.async {
      let record = self.history.append(event)
      for conn in self.connections { conn.deliver(record) }
    }
  }

  var latestSeq: Int {
    dispatchPrecondition(condition: .onQueue(queue))
    return history.latestSeq
  }

  func replay(after: Int, where matches: (ControlEvent) -> Bool) -> EventHistory.Replay {
    dispatchPrecondition(condition: .onQueue(queue))
    return history.replay(after: after, where: matches)
  }

  private func bindAndListenIfNeeded() {
    guard listenFD < 0, let stateDir, let listeningSocket,
      OrbePaths.listeningSocket(in: stateDir) == listeningSocket
    else { return }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    unlink(listeningSocket.physicalPath)
    guard listeningSocket.isCurrent else {
      Darwin.close(fd)
      return
    }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = listeningSocket.path.utf8CString
    withUnsafeMutableBytes(of: &addr.sun_path) { destination in
      pathBytes.withUnsafeBytes { destination.copyMemory(from: $0) }
    }
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
    }
    guard bound == 0 else {
      Darwin.close(fd)
      return
    }
    let path = listeningSocket.physicalPath
    let modeSet = chmod(path, 0o600) == 0
    let socketID = OrbePaths.SocketFileID(at: path)
    guard modeSet, let socketID,
      let identity = OrbePaths.recordSocketOwner(at: path, expected: socketID),
      listen(fd, 8) == 0
    else {
      Darwin.close(fd)
      unlinkOwnedSocket(socketID)
      return
    }
    ownedSocketID = socketID
    listenFD = fd
    activeSocket.withLock { $0 = listeningSocket.owning(identity) }
  }

  private func resumeAcceptIfNeeded() {
    guard listenFD >= 0, acceptSource == nil else { return }
    let fd = listenFD
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.acceptOne() }
    listenerClosed.enter()
    source.setCancelHandler { [listenerClosed] in
      Darwin.close(fd)
      listenerClosed.leave()
    }
    acceptSource = source
    source.resume()
  }

  private func unlinkOwnedSocket(_ expected: OrbePaths.SocketFileID?) {
    guard let expected, let path = listeningSocket?.physicalPath,
      OrbePaths.SocketFileID(at: path) == expected
    else { return }
    unlink(path)
  }

  private func acceptOne() {
    let cfd = accept(listenFD, nil, nil)
    guard cfd >= 0 else { return }
    attach(fd: cfd)
  }

  func adopt(fd: Int32) {
    dispatchPrecondition(condition: .notOnQueue(queue))
    queue.sync { attach(fd: fd) }
  }

  private func attach(fd: Int32) {
    dispatchPrecondition(condition: .onQueue(queue))
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      return
    }
    let conn = Connection(fd: fd, server: self, queue: queue)
    connections.insert(conn)
    conn.resume()
  }

  func remove(_ conn: Connection) {
    connections.remove(conn)
  }

  func handle(line: Data, from conn: Connection) {
    guard let value = try? JSONSerialization.jsonObject(with: line) else {
      conn.respond(id: nil, result: .failure(ControlError(code: -32700, message: "parse error")))
      return
    }
    guard let obj = value as? [String: Any], let method = obj["method"] as? String else {
      conn.respond(
        id: (value as? [String: Any])?["id"],
        result: .failure(ControlError(code: -32600, message: "invalid request")))
      return
    }
    let id = obj["id"]
    guard let verb = Self.verbs[method] else {
      conn.respond(
        id: id,
        result: .failure(ControlError(code: -32601, message: "method not found: \(method)")))
      return
    }
    let params: ControlParams
    do throws(ControlError) {
      params = try ControlParams(request: obj, line: line, accepting: verb.params)
    } catch {
      if case .silent = verb.reply { return }
      conn.respond(id: id, result: .failure(error))
      return
    }
    switch verb.reply {
    case .window(let handler):
      DispatchQueue.main.async {
        let result = self.onWindow { target in
          Result { () throws(ControlError) in try handler(target, params) }.flatMap { $0 }
        }
        self.queue.async { conn.respond(id: id, result: result) }
      }
    case .connection(let handler):
      handler(self)(id, params, conn)
    case .jobs(let missing, let handler):
      withJobs(id: id, conn: conn, missing: missing) { try handler($0, params) }
    case .silent(let handler):
      handler(self)(params)
    }
  }

  func onWindow<T>(_ body: (ControlTarget) -> Result<T, ControlError>) -> Result<T, ControlError> {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let target else { return .failure(ControlError(code: -32000, message: "no window")) }
    return body(target)
  }

  static func listWorkspaces(_ target: ControlTarget, _: ControlParams) -> Result<
    Any, ControlError
  > {
    .success(["workspaces": target.controlListWorkspaces()])
  }

  static func listTabs(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlListTabs(workspaceId: try p.optionalWorkspaceId()).map { ["tabs": $0] }
  }

  static func listAgents(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    target.controlListAgents(workspaceId: try p.optionalWorkspaceId()).map { ["agents": $0] }
  }

  static func spawn(_ target: ControlTarget, _ p: ControlParams) throws(ControlError) -> Result<
    Any, ControlError
  > {
    let selects = try p.optionalBool("select") ?? true
    let workspaceId = try p.optionalWorkspaceId()
    let cwd = try p.optionalAbsolutePath("cwd")
    let command = try p.optionalString("command")
    return target.controlSpawn(
      workspaceId: workspaceId, cwd: cwd, command: command, selects: selects,
      openedByJob: p.fromJob
    ).map { ["tabId": $0] }
  }

  static func activateWorkspace(_ target: ControlTarget, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    guard let r = target.controlActivateWorkspace(workspaceId: try p.workspaceId()) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    return .success(["activeWorkspaceId": r.activeWorkspaceId.uuidString, "tabIds": r.tabIds])
  }

  static let notATerminalTab = ControlError(code: -32000, message: "tab is not a terminal")
  static let applicationTerminating = ControlError(
    code: -32000, message: "application is terminating")

  func completionUpdate(params p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId"), let buffer = try? p.optionalString("buffer"),
      let cursor = try? p.optionalInt("cursor")
    else { return }
    DispatchQueue.main.async {
      guard let terminal = self.target?.controlResolveTab(tabId)?.terminalBody else { return }
      terminal.surfaceView?.completionUpdate(buffer: buffer, cursor: cursor, cwd: terminal.cwd)
    }
  }

  func completionEnd(params p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId") else { return }
    DispatchQueue.main.async {
      self.target?.controlResolveTab(tabId)?.terminalBody?.surfaceView?.completionEnd()
    }
  }

  func completionAccept(id: Any?, params p: ControlParams, conn: Connection) {
    let tabId: Int?
    let advance: Bool
    do throws(ControlError) {
      tabId = try p.optionalInt("tabId")
      advance = try p.optionalBool("advance") ?? true
    } catch {
      return conn.respond(id: id, result: .failure(error))
    }
    DispatchQueue.main.async {
      let result: Result<Any, ControlError>
      if let tab = tabId.flatMap({ self.target?.controlResolveTab($0) }) {
        if let terminal = tab.terminalBody {
          let applied = terminal.surfaceView?.completionAccept(advance: advance)
          result = .success(
            applied.map { ["buffer": $0.buffer, "cursor": $0.cursor] } ?? ["buffer": NSNull()])
        } else {
          result = .failure(Self.notATerminalTab)
        }
      } else {
        result = .failure(ControlError(code: -32004, message: "tab not found"))
      }
      self.queue.async { conn.respond(id: id, result: result) }
    }
  }
}
