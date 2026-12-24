import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネス実行層テスト用の共通足場（同期待機・決定論ゲート・一時スクリプト・raw AF_UNIX クライアント）。
enum HarnessTestSupport {
  static let timeout: TimeInterval = 15
  static let shortTiming = HarnessProcess.Timing(
    killGrace: 0.2,
    drainGrace: 0.2,
    exitWaitGrace: 0.2
  )

  static var fakeACPPath: String { ControlProcess.executable("orbe-fake-acp").path }
  static var orbeMcpPath: String { ControlProcess.executable("orbe-mcp").path }

  static func awaitResult<T>(
    timeout: TimeInterval = timeout,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ operation: @escaping () async throws -> T
  ) throws -> T {
    let box = LockedBox<Result<T, Error>?>(nil)
    let task = Task {
      do {
        box.set(.success(try await operation()))
      } catch {
        box.set(.failure(error))
      }
    }
    let finished = waitUntil(timeout) { box.get() != nil }
    if !finished {
      task.cancel()
      XCTFail("非同期処理が \(timeout) 秒以内に完了しなかった", file: file, line: line)
      throw CancellationError()
    }
    return try XCTUnwrap(box.get(), file: file, line: line).get()
  }

  static func awaitVoid(
    timeout: TimeInterval = timeout,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ operation: @escaping () async -> Void
  ) {
    _ = try? awaitResult(timeout: timeout, file: file, line: line) {
      await operation()
      return true
    }
  }

  static func closeConnection(_ conn: HarnessACPConnection) {
    awaitVoid(timeout: timeout) { await conn.close() }
  }

  private static let defaultPermission:
    (HarnessACPPermissionRequest) async -> HarnessACPPermissionOutcome = { _ in .cancelled }

  static func makeEvents(
    onUpdate: @escaping (HarnessACPSessionUpdate) -> Void = { _ in },
    onPermission: @escaping (HarnessACPPermissionRequest) async -> HarnessACPPermissionOutcome =
      defaultPermission,
    onExit: @escaping (HarnessACPExitReason) -> Void = { _ in },
    onQuotaStatusUpdate: @escaping (HarnessACPQuotaStatus) -> Void = { _ in }
  ) -> HarnessACPEvents {
    HarnessACPEvents(
      onUpdate: onUpdate, onPermission: onPermission, onExit: onExit,
      onQuotaStatusUpdate: onQuotaStatusUpdate)
  }

  static func makeOptions(
    kind: HarnessAgentKind = .claude,
    executable: String = fakeACPPath,
    arguments: [String] = [],
    cwd: String? = nil,
    environment: [String: String]? = ["PATH": "/usr/bin:/bin"],
    systemPrompt: String = "",
    mcpServers: [HarnessACPMCPServer] = [],
    initialModel: String? = nil,
    initialModelMode: HarnessACPInitialModelMode = .required,
    preferredApprovalModes: [String] = [],
    resumeSessionId: String? = nil,
    deliveryQueue: DispatchQueue? = nil,
    timing: HarnessProcess.Timing = .default,
    processRecorder: HarnessProcessRecorder? = nil
  ) -> HarnessACPStartOptions {
    HarnessACPStartOptions(
      kind: kind,
      executable: executable,
      arguments: arguments,
      cwd: cwd ?? TestScratch.caseDir.path,
      environment: environment,
      systemPrompt: systemPrompt,
      mcpServers: mcpServers,
      initialModel: initialModel,
      initialModelMode: initialModelMode,
      preferredApprovalModes: preferredApprovalModes,
      resumeSessionId: resumeSessionId,
      deliveryQueue: deliveryQueue,
      timing: timing,
      processRecorder: processRecorder
    )
  }

  static func makeRootExposure(
    skill: @escaping HarnessToolExposure.SkillHandler = { "skill:\($0.skill)" },
    agent: @escaping HarnessToolExposure.AgentHandler = { "agent:\($0.prompt)" },
    listModels: @escaping HarnessToolExposure.ListModelsHandler = {
      "models:\($0.cli?.rawValue ?? "all")"
    },
    askParent: @escaping HarnessToolExposure.AskParentHandler = { "parent:\($0.question)" },
    askUser: @escaping HarnessToolExposure.AskUserHandler = { "user:\($0.questions.count)" }
  ) -> HarnessToolExposure {
    .root(
      skill: skill, agent: agent, listModels: listModels, askParent: askParent, askUser: askUser)
  }

  static func readJSON(atPath path: String) throws -> HarnessJSONValue {
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    return try XCTUnwrap(HarnessJSONValue.parse(line: data), "JSON の読み取りに失敗: \(path)")
  }

  static func waitForPid(atPath path: String, timeout: TimeInterval = 5) throws -> pid_t {
    var parsed: pid_t?
    let ok = waitUntil(timeout) {
      guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let value = Int32(trimmed), value > 0 {
        parsed = value
        return true
      }
      return false
    }
    XCTAssertTrue(ok, "PID ファイルが現れなかった: \(path)")
    return try XCTUnwrap(parsed)
  }

  static func isProcessGone(_ pid: pid_t) -> Bool {
    kill(pid, 0) == -1 && errno == ESRCH
  }

  static func waitForProcessExit(_ pid: pid_t, timeout: TimeInterval = 5) -> Bool {
    waitUntil(timeout) { isProcessGone(pid) }
  }

  static func drainQueue(_ queue: DispatchQueue) {
    queue.sync {}
  }

  /// インライン Python スタブ向けの最小 `mode` configOption 定義（`auto` 既定一致で不要 RPC を避ける）。
  static let defaultModeConfigOptionPython: String = [
    #"{"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":"auto","#,
    #""options":[{"value":"default","name":"default"},{"value":"auto","name":"auto"},"#,
    #"{"value":"agent","name":"agent"},{"value":"bypassPermissions","name":"bypassPermissions"}]}"#,
  ].joined()
}

final class LockedBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  init(_ initial: Value) { value = initial }

  func get() -> Value {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func set(_ newValue: Value) {
    lock.lock()
    value = newValue
    lock.unlock()
  }

  @discardableResult
  func mutate<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}

/// 並行 `Task` の開始・解除・キャンセルを決定論的に待ち合わせるゲート。
final class AsyncGate: @unchecked Sendable {
  private let lock = NSLock()
  private var entered = false
  private var released = false
  private var cancelled = false
  private var continuation: CheckedContinuation<Bool, Never>?

  var hasEntered: Bool {
    lock.lock()
    defer { lock.unlock() }
    return entered
  }

  var wasCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  /// `resumeOnCancel == false` の場合、Task キャンセルを記録しつつ `release()` まで戻らない。
  func wait(resumeOnCancel: Bool = true) async -> Bool {
    await withTaskCancellationHandler {
      await withCheckedContinuation { cont in
        lock.lock()
        entered = true
        if released {
          lock.unlock()
          cont.resume(returning: true)
          return
        }
        if cancelled, resumeOnCancel {
          lock.unlock()
          cont.resume(returning: false)
          return
        }
        continuation = cont
        lock.unlock()
      }
    } onCancel: {
      lock.lock()
      cancelled = true
      let cont = resumeOnCancel ? continuation : nil
      if resumeOnCancel { continuation = nil }
      lock.unlock()
      cont?.resume(returning: false)
    }
  }

  func release() {
    lock.lock()
    released = true
    let cont = continuation
    continuation = nil
    lock.unlock()
    cont?.resume(returning: true)
  }
}

/// テスト用の同期 `AF_UNIX` NDJSON クライアント（`SO_NOSIGPIPE`・`poll` タイムアウト付き）。
final class RawUnixSocketClient {
  private(set) var fd: Int32
  private var buffer = Data()

  init(path: String) throws {
    var addr = try makeUnixSocketAddress(path: path)
    let sock = socket(AF_UNIX, SOCK_STREAM, 0)
    guard sock >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    var one: Int32 = 1
    _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let rc = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(sock, $0, len) }
    }
    guard rc == 0 else {
      let code = errno
      Darwin.close(sock)
      throw POSIXError(.init(rawValue: code) ?? .ECONNREFUSED)
    }
    self.fd = sock
  }

  deinit { close() }

  func close() {
    guard fd >= 0 else { return }
    Darwin.close(fd)
    fd = -1
  }

  func sendRaw(_ data: Data) throws {
    try data.withUnsafeBytes { raw in
      guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
      var sent = 0
      while sent < data.count {
        let n = Darwin.write(fd, base + sent, data.count - sent)
        if n > 0 {
          sent += n
        } else if n < 0, errno == EINTR {
          continue
        } else {
          throw POSIXError(.init(rawValue: n == 0 ? EPIPE : errno) ?? .EPIPE)
        }
      }
    }
  }

  func sendLine(_ text: String) throws {
    try sendRaw(Data((text + "\n").utf8))
  }

  func hasReadableData() -> Bool {
    if !buffer.isEmpty { return true }
    guard fd >= 0 else { return false }
    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    return poll(&pfd, 1, 0) > 0
  }

  func readLine(timeout: TimeInterval = 5) -> Data? {
    let deadline = Date().addingTimeInterval(timeout)
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      if let nl = buffer.firstIndex(of: 0x0A) {
        let line = Data(buffer[..<nl])
        buffer.removeSubrange(buffer.startIndex...nl)
        return line
      }
      let remaining = deadline.timeIntervalSinceNow
      if remaining <= 0 { return nil }
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = poll(&pfd, 1, max(1, Int32(remaining * 1000)))
      if ready < 0, errno == EINTR { continue }
      if ready <= 0 { return nil }
      let n = Darwin.read(fd, &chunk, chunk.count)
      if n > 0 {
        buffer.append(contentsOf: chunk[0..<n])
      } else if n < 0, errno == EINTR {
        continue
      } else {
        return nil
      }
    }
  }

  func readJSON(timeout: TimeInterval = 5) throws -> HarnessJSONValue? {
    guard let line = readLine(timeout: timeout) else { return nil }
    return try XCTUnwrap(HarnessJSONValue.parse(line: line), "応答 JSON の解析に失敗")
  }

  func waitForEOF(timeout: TimeInterval = 5) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    var chunk = [UInt8](repeating: 0, count: 4096)
    while deadline.timeIntervalSinceNow > 0 {
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ms = max(1, Int32(deadline.timeIntervalSinceNow * 1000))
      let ready = poll(&pfd, 1, ms)
      if ready < 0, errno == EINTR { continue }
      if ready <= 0 { return false }
      let n = Darwin.read(fd, &chunk, chunk.count)
      if n == 0 { return true }
      if n < 0, errno == EINTR { continue }
      if n < 0 { return true }
    }
    return false
  }
}

private func makeUnixSocketAddress(path: String) throws -> sockaddr_un {
  let bytes = path.utf8CString
  let capacity = HarnessSocketDirectory.sunPathCapacity
  guard bytes.count <= capacity else { throw POSIXError(.ENAMETOOLONG) }
  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutablePointer(to: &addr.sun_path) { raw in
    raw.withMemoryRebound(to: CChar.self, capacity: capacity) { dst in
      bytes.withUnsafeBufferPointer { src in
        guard let base = src.baseAddress else { return }
        dst.update(from: base, count: src.count)
      }
    }
  }
  return addr
}

/// `orbe-mcp --relay` 単体検証用の最小 `AF_UNIX` 待ち受けソケット（`TestScratch.root` 直下）。
func bindTemporaryUnixListener(at path: String) throws -> Int32 {
  var addr = try makeUnixSocketAddress(path: path)
  _ = unlink(path)
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
  var one: Int32 = 1
  _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
  let len = socklen_t(MemoryLayout<sockaddr_un>.size)
  let rc = withUnsafePointer(to: &addr) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
  }
  guard rc == 0, listen(fd, 4) == 0 else {
    let code = errno
    Darwin.close(fd)
    throw POSIXError(.init(rawValue: code) ?? .EIO)
  }
  return fd
}
