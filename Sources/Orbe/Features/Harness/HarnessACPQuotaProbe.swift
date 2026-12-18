import Darwin
import Foundation

/// 未接続時のプラン使用量取得（`codex-acp` のセッション無し `quota/status`、`agy usage --json`）を担う本番プロバイダ。
/// `claude` は裏で仮セッションを開かないため常に `.unavailable` を返す。
/// 起動中のプローブは同期停止ハンドラ台帳に載り、`signalImmediateStopAll()` で一括停止できる。
final class HarnessStandaloneUsageProvider: HarnessUsageProvider, @unchecked Sendable {
  private static let stdoutLimit = 1 << 20
  private static let stderrLimit = 4_096

  private let adapterResolver: HarnessAdapterResolver
  private let pathProvider: @Sendable () -> String
  private let timeout: TimeInterval
  private let lock = NSLock()
  private var stoppers: [UUID: @Sendable () -> Void] = [:]

  init(
    adapterResolver: HarnessAdapterResolver,
    pathProvider: @escaping @Sendable () -> String,
    timeout: TimeInterval
  ) {
    self.adapterResolver = adapterResolver
    self.pathProvider = pathProvider
    self.timeout = timeout
  }

  func fetchStandaloneQuota(
    for kind: HarnessAgentKind,
    customAdapterCommand: String?
  ) async -> HarnessUsageFetchOutcome {
    switch kind {
    case .claude: .unavailable
    case .codex: await probeCodex(customAdapterCommand: customAdapterCommand)
    case .agy: await runAgyUsage()
    }
  }

  func signalImmediateStopAll() {
    let pending = lock.withLock { Array(stoppers.values) }
    for stop in pending {
      stop()
    }
  }

  private func register(_ stop: @escaping @Sendable () -> Void) -> UUID {
    let id = UUID()
    lock.withLock { stoppers[id] = stop }
    return id
  }

  private func unregister(_ id: UUID) {
    _ = lock.withLock { stoppers.removeValue(forKey: id) }
  }

  // MARK: - codex（HarnessProcess による双方向 NDJSON）

  private func probeCodex(customAdapterCommand: String?) async -> HarnessUsageFetchOutcome {
    let resolver = adapterResolver
    let pathProvider = self.pathProvider
    let command = await Task.detached { () -> HarnessAdapterCommand? in
      try? resolver.resolveCommand(
        for: .codex, customCommand: customAdapterCommand, path: pathProvider())
    }.value
    guard let command else { return .unavailable }
    guard !Task.isCancelled else { return .failed }
    let queue = DispatchQueue(label: "dev.orbe.harness.usage.codex")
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
      return .unavailable
    } catch {
      return .failed
    }
    let id = register { process.terminateSignalSync(cause: .requested) }
    let exchange = HarnessQuotaProbeExchange(process: process, queue: queue)
    exchange.start()
    let timeout = self.timeout
    let outcome = await withTaskCancellationHandler {
      await withTaskGroup(of: HarnessUsageFetchOutcome?.self) { group in
        group.addTask { await exchange.run() }
        group.addTask {
          try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
          guard !Task.isCancelled else { return nil }
          process.terminateSignalSync(cause: .requested)
          return .failed
        }
        var first: HarnessUsageFetchOutcome?
        for await result in group where first == nil {
          first = result
          group.cancelAll()
        }
        return first ?? .failed
      }
    } onCancel: {
      process.terminateSignalSync(cause: .requested)
    }
    await process.terminate(cause: .requested)
    unregister(id)
    return Task.isCancelled ? .failed : outcome
  }

  // MARK: - agy（BackgroundProcess によるワンショット実行）

  private final class ProcessBox: @unchecked Sendable {
    let process: BackgroundProcess
    init(_ process: BackgroundProcess) { self.process = process }
  }

  private func runAgyUsage() async -> HarnessUsageFetchOutcome {
    let pathProvider = self.pathProvider
    let resolved = await Task.detached { () -> (executable: String, path: String)? in
      let path = pathProvider()
      return HarnessProcess.resolveExecutable("agy", path: path).map { ($0, path) }
    }.value
    guard let resolved else { return .unavailable }
    guard !Task.isCancelled else { return .failed }
    var environment = HarnessProcess.sanitizedEnvironment(from: adapterResolver.baseEnvironment)
    environment["PATH"] = resolved.path
    let box = ProcessBox(
      BackgroundProcess(
        BackgroundProcess.Spec(
          executable: resolved.executable,
          arguments: ["usage", "--json"],
          environment: environment,
          directory: FileManager.default.temporaryDirectory.path,
          stdin: nil,
          elapsedLimit: timeout,
          idleLimit: nil,
          stdout: .collect(.init(limit: Self.stdoutLimit, overflowStops: true)),
          stderr: .init(limit: Self.stderrLimit, overflowStops: false, retention: .tail))))
    let id = register { box.process.stop() }
    let outcome = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          continuation.resume(returning: box.process.run())
        }
      }
    } onCancel: {
      box.process.stop()
    }
    unregister(id)
    if Task.isCancelled { return .failed }
    return Self.classifyAgyOutcome(outcome)
  }

  static func classifyAgyOutcome(_ outcome: BackgroundProcess.Outcome) -> HarnessUsageFetchOutcome {
    switch outcome.ending {
    case .exited(0):
      switch HarnessAgyUsageParse.parse(outcome.stdout.data) {
      case .pools(let pools): return pools.isEmpty ? .unavailable : .loaded(pools)
      case .unavailable: return .unavailable
      case .malformed: return .failed
      }
    case .exited:
      return HarnessAgyUsageParse.parse(outcome.stdout.data) == .unavailable
        ? .unavailable : .failed
    case .launchFailed(let code):
      return code == ENOENT ? .unavailable : .failed
    case .stopped, .limited, .signaled:
      return .failed
    }
  }
}

/// `codex-acp` へセッションを開かずに `initialize` → `quota/status` だけを交わす最小 JSON-RPC 交換。
/// 状態は `process` と共有するキューに閉じ、プロセス終了で未応答の要求をすべて解く。
private final class HarnessQuotaProbeExchange: @unchecked Sendable {
  private enum Reply {
    case result(HarnessJSONValue)
    case error(code: Int64)
    case exited
  }

  /// 枠が無い・未認証・未対応が確定する JSON-RPC エラー（`-32000` は ACP の認証要求）。
  private static let unavailableErrorCodes: Set<Int64> = [-32000, -32600, -32601]

  private let process: HarnessProcess
  private let queue: DispatchQueue
  private var pending: [Int64: CheckedContinuation<Reply, Never>] = [:]
  private var exited = false

  init(process: HarnessProcess, queue: DispatchQueue) {
    self.process = process
    self.queue = queue
  }

  func start() {
    process.start(
      onLine: { [weak self] line in self?.handleLine(line) },
      onExit: { [weak self] _ in self?.handleExit() })
  }

  func run() async -> HarnessUsageFetchOutcome {
    let initialize = await request(
      id: 1,
      method: "initialize",
      params: [
        "protocolVersion": .int(1),
        "clientInfo": .object(["name": .string("orbe"), "version": .string("0.1.0")]),
        "clientCapabilities": .object([:]),
      ])
    guard case .result(let info) = initialize else { return .failed }
    guard info["protocolVersion"] == .int(1),
      info["agentCapabilities"]?["quota"]?.objectValue != nil
    else {
      return .unavailable
    }
    switch await request(id: 2, method: "quota/status", params: [:]) {
    case .result(let value):
      guard let status = HarnessACPDecode.quotaStatus(value) else { return .failed }
      let pools = HarnessQuotaPool.from(acpStatus: status, kind: .codex)
      return pools.isEmpty ? .unavailable : .loaded(pools)
    case .error(let code):
      return Self.unavailableErrorCodes.contains(code) ? .unavailable : .failed
    case .exited:
      return .failed
    }
  }

  private func request(
    id: Int64,
    method: String,
    params: [String: HarnessJSONValue]
  ) async -> Reply {
    let payload = HarnessJSONValue.object([
      "jsonrpc": .string("2.0"),
      "id": .int(id),
      "method": .string(method),
      "params": .object(params),
    ])
    guard let data = payload.encodeNDJSON() else { return .exited }
    return await withCheckedContinuation { continuation in
      queue.async { [self] in
        guard !exited else {
          continuation.resume(returning: .exited)
          return
        }
        pending[id] = continuation
        process.write(data)
      }
    }
  }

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
