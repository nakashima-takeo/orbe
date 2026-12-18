import Foundation

/// 起動中の一時プローブを同期で止めるための台帳（アプリ終了の安全網）。
final class HarnessProbeStoppers: @unchecked Sendable {
  private let lock = NSLock()
  private var stoppers: [UUID: @Sendable () -> Void] = [:]

  func register(_ stop: @escaping @Sendable () -> Void) -> UUID {
    let id = UUID()
    lock.withLock { stoppers[id] = stop }
    return id
  }

  func unregister(_ id: UUID) {
    _ = lock.withLock { stoppers.removeValue(forKey: id) }
  }

  func stopAll() {
    let pending = lock.withLock { Array(stoppers.values) }
    for stop in pending {
      stop()
    }
  }
}

/// `agy` CLI のワンショット実行（`agy usage --json`・`agy models`）。
enum HarnessAgyCommand {
  enum Run {
    case notFound
    case cancelled
    case finished(BackgroundProcess.Outcome)
  }

  private static let stdoutLimit = 1 << 20
  private static let stderrLimit = 4_096

  private final class ProcessBox: @unchecked Sendable {
    let process: BackgroundProcess
    init(_ process: BackgroundProcess) { self.process = process }
  }

  static func run(
    arguments: [String],
    baseEnvironment: [String: String]?,
    pathProvider: @escaping @Sendable () -> String,
    timeout: TimeInterval,
    stoppers: HarnessProbeStoppers
  ) async -> Run {
    let resolved = await Task.detached { () -> (executable: String, path: String)? in
      let path = pathProvider()
      return HarnessProcess.resolveExecutable("agy", path: path).map { ($0, path) }
    }.value
    guard let resolved else { return .notFound }
    guard !Task.isCancelled else { return .cancelled }
    var environment = HarnessProcess.sanitizedEnvironment(from: baseEnvironment)
    environment["PATH"] = resolved.path
    let box = ProcessBox(
      BackgroundProcess(
        BackgroundProcess.Spec(
          executable: resolved.executable,
          arguments: arguments,
          environment: environment,
          directory: FileManager.default.temporaryDirectory.path,
          stdin: nil,
          elapsedLimit: timeout,
          idleLimit: nil,
          stdout: .collect(.init(limit: stdoutLimit, overflowStops: true)),
          stderr: .init(limit: stderrLimit, overflowStops: false, retention: .tail))))
    let id = stoppers.register { box.process.stop() }
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: box.process.run())
        }
      }
    } onCancel: {
      box.process.stop()
    }
    stoppers.unregister(id)
    return Task.isCancelled ? .cancelled : .finished(outcome)
  }
}

/// ACP アダプタへセッションを開かずに最小限の JSON-RPC 要求だけを交わす交換口。
/// 状態は `process` と共有するキューに閉じ、プロセス終了で未応答の要求をすべて解く。
final class HarnessACPProbeExchange: @unchecked Sendable {
  enum Reply {
    case result(HarnessJSONValue)
    case error(code: Int64)
    case exited
  }

  /// 枠やモデル一覧が無い・未認証・未対応が確定する JSON-RPC エラー（`-32000` は ACP の認証要求）。
  static let unavailableErrorCodes: Set<Int64> = [-32000, -32600, -32601]

  private let process: HarnessProcess
  private let queue: DispatchQueue
  private var pending: [Int64: CheckedContinuation<Reply, Never>] = [:]
  private var nextRequestId: Int64 = 1
  private var exited = false

  private init(process: HarnessProcess, queue: DispatchQueue) {
    self.process = process
    self.queue = queue
  }

  enum RunFailure: Error {
    case executableNotFound
    case launchFailed
    /// 取消・時間切れ。
    case timedOut
  }

  /// アダプタを起動して `body` を上限時間内で実行し、完了・取消・時間切れのいずれでもプロセスを回収する。
  static func run<T: Sendable>(
    command: HarnessAdapterCommand,
    label: String,
    timeout: TimeInterval,
    stoppers: HarnessProbeStoppers,
    body: @escaping @Sendable (HarnessACPProbeExchange) async -> T
  ) async -> Result<T, RunFailure> {
    let queue = DispatchQueue(label: label)
    let process: HarnessProcess
    do {
      process = try HarnessProcess.launch(
        HarnessProcess.LaunchSpec(
          executable: command.executable,
          arguments: command.arguments,
          cwd: FileManager.default.temporaryDirectory.path,
          environment: command.environment,
          timing: .default),
        queue: queue)
    } catch HarnessACPError.executableNotFound {
      return .failure(.executableNotFound)
    } catch {
      return .failure(.launchFailed)
    }
    let id = stoppers.register { process.terminateSignalSync(cause: .requested) }
    let exchange = HarnessACPProbeExchange(process: process, queue: queue)
    exchange.start()
    let outcome: T? = await withTaskCancellationHandler {
      await withTaskGroup(of: T?.self) { group in
        group.addTask { await body(exchange) }
        group.addTask {
          try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
          if !Task.isCancelled { process.terminateSignalSync(cause: .requested) }
          return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
      }
    } onCancel: {
      process.terminateSignalSync(cause: .requested)
    }
    await process.terminate(cause: .requested)
    stoppers.unregister(id)
    guard let outcome, !Task.isCancelled else { return .failure(.timedOut) }
    return .success(outcome)
  }

  private func start() {
    process.start(
      onLine: { [weak self] line in self?.handleLine(line) },
      onExit: { [weak self] _ in self?.handleExit() })
  }

  enum Handshake {
    case accepted(capabilities: HarnessJSONValue)
    case unsupportedVersion
    case failed
  }

  /// `protocolVersion: 1` の `initialize` を交わし、合意できたときに `agentCapabilities` を返す。
  func initialize() async -> Handshake {
    let reply = await request(
      method: "initialize",
      params: [
        "protocolVersion": .int(1),
        "clientInfo": .object(["name": .string("orbe"), "version": .string("0.1.0")]),
        "clientCapabilities": .object([:]),
      ])
    guard case .result(let info) = reply else { return .failed }
    guard info["protocolVersion"] == .int(1) else { return .unsupportedVersion }
    return .accepted(capabilities: info["agentCapabilities"] ?? .object([:]))
  }

  func request(
    method: String,
    params: [String: HarnessJSONValue]
  ) async -> Reply {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        guard !exited else {
          continuation.resume(returning: .exited)
          return
        }
        let id = nextRequestId
        nextRequestId += 1
        let payload = HarnessJSONValue.object([
          "jsonrpc": .string("2.0"),
          "id": .int(id),
          "method": .string(method),
          "params": .object(params),
        ])
        guard let data = payload.encodeNDJSON() else {
          continuation.resume(returning: .exited)
          return
        }
        pending[id] = continuation
        process.write(data)
      }
    }
  }

  /// 応答（`method` を持たず `id` が未応答の要求に一致する行）だけを受理し、通知行は読み飛ばす。
  private func handleLine(_ line: Data) {
    dispatchPrecondition(condition: .onQueue(queue))
    guard let obj = HarnessJSONValue.parse(line: line)?.objectValue, obj["method"] == nil,
      let id = obj["id"]?.intValue, let continuation = pending.removeValue(forKey: id)
    else {
      return
    }
    if let error = obj["error"]?.objectValue {
      continuation.resume(returning: .error(code: error["code"]?.intValue ?? -32603))
    } else if let result = obj["result"] {
      continuation.resume(returning: .result(result))
    } else {
      continuation.resume(returning: .error(code: -32603))
    }
  }

  private func handleExit() {
    dispatchPrecondition(condition: .onQueue(queue))
    exited = true
    let waiting = pending
    pending.removeAll()
    for continuation in waiting.values {
      continuation.resume(returning: .exited)
    }
  }
}
