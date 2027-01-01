import Darwin
import Foundation
import OrbeJobCore
import OrbePaths
import OrbeTerminalWire
import os

final class ControlServer {
  nonisolated(unsafe) static let shared = ControlServer(stateDir: StateDir.base())

  weak var target: ControlTarget?
  weak var screen: ControlScreen?
  var jobs: JobRunner?
  weak var remoteAccess: RemoteAccess?
  var onQuitForUpdate: (_ onDecision: @escaping (Bool) -> Void) -> Void = { $0(false) }

  let queue = DispatchQueue(label: "dev.orbe.control")
  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private let listenerClosed = DispatchGroup()
  private(set) var connections: [Connection] = [] {
    didSet { updateRemoteStateWatched() }
  }
  let isRemoteStateWatched = OSAllocatedUnfairLock(initialState: false)
  var isRemoteStateScheduled = false
  private var history = EventHistory(capacity: EventHistory.retainedRecords)
  private let stateDir: URL?
  private let listeningSocket: OrbePaths.ControlSocket?
  private let ownedSocket = OSAllocatedUnfairLock<OrbePaths.SocketIdentity?>(initialState: nil)

  var configuredSocketPath: String { listeningSocket?.path ?? "" }

  var socketPath: String {
    guard let listeningSocket, let owned = ownedSocket.withLock({ $0 }),
      listeningSocket.observe()?.identity == owned
    else { return "" }
    return listeningSocket.path
  }

  init(stateDir: URL?) {
    self.stateDir = stateDir
    listeningSocket = stateDir.flatMap { directory in
      switch OrbePaths.resolveListeningSocket(in: directory) {
      case .success(let socket): return socket
      case .failure(let failure):
        Log.control.error(
          """
          control API disabled: \(failure.summary, privacy: .public) \
          (\(directory.path, privacy: .private))
          """)
        return nil
      }
    }
  }

  func prepareSocket() {
    queue.sync { self.publishSocketIfNeeded() }
  }

  func start(target: ControlTarget, screen: ControlScreen?) {
    self.target = target
    self.screen = screen
    queue.async {
      self.publishSocketIfNeeded()
      self.startAcceptingIfNeeded()
    }
  }

  func stop() {
    target = nil
    screen = nil
    jobs = nil
    queue.sync {
      connections.forEach { $0.close() }
      connections.removeAll()
      withdrawSocket()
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

  private func publishSocketIfNeeded() {
    guard listenFD < 0, let stateDir, let listeningSocket,
      OrbePaths.listeningSocket(in: stateDir) == listeningSocket
    else { return }
    withExclusiveAccess(to: listeningSocket) {
      guard let pending = UnpublishedControlSocket(replacing: listeningSocket), pending.publish()
      else {
        Log.control.error("cannot publish the socket at \(listeningSocket.path, privacy: .private)")
        return
      }
      listenFD = pending.descriptor
      ownedSocket.withLock { $0 = pending.identity }
    }
  }

  private func withdrawSocket() {
    let owned = ownedSocket.withLock { identity in
      defer { identity = nil }
      return identity
    }
    if let acceptSource {
      acceptSource.cancel()
      self.acceptSource = nil
    } else if listenFD >= 0 {
      Darwin.close(listenFD)
    }
    listenFD = -1
    if let owned { unlinkSocket(owned) }
  }

  private func unlinkSocket(_ owned: OrbePaths.SocketIdentity) {
    guard let listeningSocket else { return }
    withExclusiveAccess(to: listeningSocket) {
      let path = listeningSocket.physicalPath
      if OrbePaths.FileID(socketAt: path) == owned.fileID { unlink(path) }
    }
  }

  private func withExclusiveAccess(to socket: OrbePaths.ControlSocket, _ body: () -> Void) {
    let directory = URL(fileURLWithPath: socket.directory, isDirectory: true)
    let lock = StateDirLock.acquire(.controlSocket, in: directory, waitsForHolder: true)
    withExtendedLifetime(lock, body)
  }

  private func startAcceptingIfNeeded() {
    guard listenFD >= 0, acceptSource == nil else { return }
    let fd = listenFD
    do {
      try UnixSocket.startListening(on: fd)
    } catch {
      Log.control.error(
        """
        cannot listen on the socket at \(self.configuredSocketPath, privacy: .private): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      withdrawSocket()
      return
    }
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

  private func acceptOne() {
    guard let descriptor = try? UnixSocket.accept(from: listenFD) else { return }
    attach(fd: descriptor, peer: .controlSocket)
  }

  func adopt(fd: Int32) {
    dispatchPrecondition(condition: .notOnQueue(queue))
    _ = queue.sync { attach(fd: fd, peer: .controlSocket) }
  }

  @discardableResult
  func attach(fd: Int32, peer: ControlPeer) -> Connection? {
    dispatchPrecondition(condition: .onQueue(queue))
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) >= 0 else {
      Darwin.close(fd)
      return nil
    }
    let conn = Connection(fd: fd, peer: peer, server: self, queue: queue)
    connections.append(conn)
    conn.resume()
    return conn
  }

  func remove(_ conn: Connection) {
    connections.removeAll { $0 === conn }
  }

  func handle(line: Data, from conn: Connection) {
    guard JSONNesting.isWithin(JSONNesting.longest, line),
      let value = try? JSONSerialization.jsonObject(with: line)
    else {
      conn.respond(id: nil, result: .failure(ControlError(code: -32700, message: "parse error")))
      return
    }
    let object = value as? [String: Any]
    let id = object?["id"]
    // JSONSerialization は、-1e400 のような数を負の無限大として読む。書くときは、捕まえられない例外で異常終了する。
    let canReturnId = JSONSerialization.isValidJSONObject([id ?? NSNull()])
    guard canReturnId, let request = object, let method = request["method"] as? String else {
      conn.respond(
        id: canReturnId ? id : nil,
        result: .failure(ControlError(code: -32600, message: "invalid request")))
      return
    }
    let peer = conn.peer
    guard let verb = peer.verb(named: method) else {
      conn.respond(id: id, result: .failure(peer.refusal(of: method)))
      return
    }
    let params: ControlParams
    do throws(ControlError) {
      params = try ControlParams(request: request, line: line, accepting: verb.params)
    } catch {
      if case .silent = verb.reply { return }
      conn.respond(id: id, result: .failure(error))
      return
    }
    switch verb.reply {
    case .session(let handler):
      answer(id: id, conn: conn) { () throws(ControlError) in
        try handler(self.requireTarget(for: peer), params)
      }
    case .screen(let handler):
      answer(id: id, conn: conn) { () throws(ControlError) in
        try handler(self.requireScreen(), params)
      }
    case .task(let handler):
      conn.answer(id: id) {
        do throws(ControlError) {
          return try await handler(self.requireTarget(for: peer), params)
        } catch {
          return .failure(error)
        }
      }
    case .connection(let handler):
      handler(self)(id, params, conn)
    case .jobs(let missing, let handler):
      withJobs(id: id, conn: conn, missing: missing) { try handler($0, params) }
    case .silent(let handler):
      DispatchQueue.main.async {
        if let screen = self.screen { handler(screen, params) }
      }
    }
  }

  private func answer(
    id: Any?, conn: Connection,
    _ body: @escaping () throws(ControlError) -> Result<Any, ControlError>
  ) {
    DispatchQueue.main.async {
      let result = Result { () throws(ControlError) in try body() }.flatMap { $0 }
      self.queue.async { conn.respond(id: id, result: result) }
    }
  }

  func requireTarget(for peer: ControlPeer) throws(ControlError) -> ControlTarget {
    if case .device = peer {
      _ = try MainActor.assumeIsolated {
        Result { () throws(ControlError) in try self.requireRemoteAccess(for: peer) }
      }.get()
    }
    return try require(target, orThrow: Self.applicationTerminating)
  }

  private func requireScreen() throws(ControlError) -> ControlScreen {
    try require(screen, orThrow: Self.noWindow)
  }

  private func require<Receiver>(_ receiver: Receiver?, orThrow error: ControlError)
    throws(ControlError) -> Receiver
  {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let receiver else { throw error }
    return receiver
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
  private static let noWindow = ControlError(code: -32000, message: "no window")

  static func completionUpdate(_ screen: ControlScreen, _ p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId"), let buffer = try? p.optionalString("buffer"),
      let cursor = try? p.optionalInt("cursor")
    else { return }
    screen.controlCompletionUpdate(tabId: tabId, buffer: buffer, cursor: cursor)
  }

  static func completionEnd(_ screen: ControlScreen, _ p: ControlParams) {
    guard let tabId = try? p.optionalInt("tabId") else { return }
    screen.controlCompletionEnd(tabId: tabId)
  }

  static func completionAccept(_ screen: ControlScreen, _ p: ControlParams) throws(ControlError)
    -> Result<Any, ControlError>
  {
    let tabId = try p.optionalInt("tabId")
    let advance = try p.optionalBool("advance") ?? true
    return screen.controlCompletionAccept(tabId: tabId, advance: advance)
  }
}
