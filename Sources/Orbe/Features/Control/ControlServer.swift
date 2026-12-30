import Darwin
import Foundation

final class ControlServer {
  nonisolated(unsafe) static let shared = ControlServer()

  weak var target: ControlTarget?
  weak var harness: ControlHarnessTarget?
  weak var screen: ControlScreen?
  var jobs: JobRunner?
  var onQuitForUpdate: (_ onDecision: @escaping (Bool) -> Void) -> Void = { $0(false) }

  private struct SocketID: Equatable {
    let dev: dev_t
    let ino: ino_t
  }

  let queue = DispatchQueue(label: "dev.orbe.control")
  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private var ownedSocketID: SocketID?
  private var connections: Set<Connection> = []
  private var history = EventHistory(capacity: EventHistory.retainedRecords)
  private(set) var socketPath = ""

  private init() {
    guard let dir = StateDir.base() else { return }
    let path = dir.appendingPathComponent("control.sock").path
    guard path.utf8.count < 104 else {
      NSLog("%@", "[control] socket path too long, control API disabled: \(path)")
      return
    }
    socketPath = path
  }

  func start(target: ControlTarget, harness: ControlHarnessTarget?, screen: ControlScreen?) {
    self.target = target
    self.harness = harness
    self.screen = screen
    guard !socketPath.isEmpty else { return }
    queue.async { self.openSocket() }
  }

  func stop() {
    target = nil
    harness = nil
    screen = nil
    jobs = nil
    queue.sync {
      acceptSource?.cancel()
      acceptSource = nil
      connections.forEach { $0.close() }
      connections.removeAll()
      listenFD = -1
      let owned = ownedSocketID
      ownedSocketID = nil
      unlinkOwnedSocket(owned)
    }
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

  private func openSocket() {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    unlink(socketPath)

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = socketPath.utf8CString
    withUnsafeMutablePointer(to: &addr.sun_path) { raw in
      raw.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
        pathBytes.withUnsafeBufferPointer { src in
          dst.update(from: src.baseAddress!, count: min(src.count, 104))
        }
      }
    }
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
    }
    guard bound == 0 else {
      Darwin.close(fd)
      return
    }
    let socketID = Self.socketFileID(at: socketPath)
    guard listen(fd, 8) == 0 else {
      Darwin.close(fd)
      unlinkOwnedSocket(socketID)
      return
    }
    ownedSocketID = socketID
    chmod(socketPath, 0o600)
    listenFD = fd

    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    source.setEventHandler { [weak self] in self?.acceptOne() }
    source.setCancelHandler { Darwin.close(fd) }
    acceptSource = source
    source.resume()
  }

  private static func socketFileID(at path: String) -> SocketID? {
    var st = stat()
    guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { return nil }
    return SocketID(dev: st.st_dev, ino: st.st_ino)
  }

  private func unlinkOwnedSocket(_ expected: SocketID?) {
    guard let expected, !socketPath.isEmpty, Self.socketFileID(at: socketPath) == expected else {
      return
    }
    unlink(socketPath)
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
    case .session(let handler):
      answer(id: id, conn: conn) { () throws(ControlError) in
        try handler(self.requireTarget(), params)
      }
    case .harness(let handler):
      answer(id: id, conn: conn) { () throws(ControlError) in
        try handler(self.requireHarness(), params)
      }
    case .screen(let handler):
      answer(id: id, conn: conn) { () throws(ControlError) in
        try handler(self.requireScreen(), params)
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

  func requireTarget() throws(ControlError) -> ControlTarget {
    try require(target, orThrow: Self.applicationTerminating)
  }

  func requireHarness() throws(ControlError) -> ControlHarnessTarget {
    try require(harness, orThrow: Self.noWindow)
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
