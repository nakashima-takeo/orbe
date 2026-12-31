import Foundation
import OrbePaths
import OrbeTerminalCore

// 端末を動かしたまま、このプロセスの中身を、別の版の実行ファイルに入れ替える。
struct HostSwap {
  struct Failure: Error {
    static let readingTimedOut = Failure("reading the handover took too long")

    let reason: String

    init(_ reason: String) {
      self.reason = reason
    }
  }

  private struct StoppedTerminal {
    let terminal: HostedTerminal.Suspended
    var handover: TerminalHandover?
  }

  // 画面側は、この合計（21 秒）で決まることを前提に、答えを待つ時間を決めている。
  private static let launchLimit = DispatchTimeInterval.seconds(10)
  private static let otherConnectionsLimit = DispatchTimeInterval.seconds(1)
  private static let stopLimit = DispatchTimeInterval.seconds(10)
  private static let retryInterval: useconds_t = 100_000
  // 知らせる行は、端末 1 つにつき 60 バイトに満たない。
  private static let reportSizeLimit = 1024 * 1024

  let executable: HostExecutable
  let server: TerminalHostServer
  let connection: TerminalConnection

  // 成功すると、このプロセスは新しい版になり、戻らない。
  func run() -> Failure {
    do {
      let trial = try LaunchTrial(executable, until: .now() + Self.launchLimit) {
        server.isSwapRequested(by: connection)
      }
      try server.withOnlyConnection(connection, until: .now() + Self.otherConnectionsLimit) {
        try replaceThisProcess($0, after: trial)
      }
    } catch {
      return error as? Failure ?? Failure("\(error)")
    }
  }

  private func replaceThisProcess(
    _ terminals: [TerminalID: HostedTerminal], after trial: LaunchTrial
  ) throws -> Never {
    let deadline = DispatchTime.now() + Self.stopLimit
    let isSameGhostty =
      trial.ghosttyCommit != nil && trial.ghosttyCommit == TerminalConnection.ghosttyCommit
    let encoding: ScreenEncoding = isSameGhostty ? .snapshot : .vt
    let suspended = try Self.stop(terminals, until: deadline)
    defer { suspended.forEach { $0.terminal.resume() } }
    var stopped = try suspended.concurrentMap { id, terminal in
      Result { () throws(HostedTerminal.ScreenUnavailable) in
        StoppedTerminal(terminal: terminal, handover: try terminal.handover(id, as: encoding))
      }
    }.map { try $0.get() }
    while .now() < deadline {
      let handover = Handover(
        lock: server.instance.lock.fd, listener: server.instance.listener,
        reportListener: server.instance.reportListener, connection: connection.descriptor,
        openFileLimit: OpenFileLimit.original,
        terminals: stopped.compactMap(\.handover))
      let file = try handover.write()
      let unreadable = try unreadableTerminals(
        in: file, of: handover, at: trial.paths, expecting: trial.identity, until: deadline)
      if unreadable.isEmpty {
        try trial.finish()
        try file.seek(toOffset: 0)
        try withExtendedLifetime(file) {
          try executable.replaceThisProcess(
            TerminalHostLaunch(
              paths: server.instance.paths, mode: .resume(handover: file.fileDescriptor)),
            passing: [file.fileDescriptor] + handover.descriptors, expecting: trial.identity)
        }
      }
      for index in stopped.indices {
        guard let id = stopped[index].handover?.id, unreadable.contains(id) else { continue }
        try Self.simplifyScreen(of: &stopped[index], id)
      }
    }
    throw Failure.readingTimedOut
  }

  // 画面の書き出しは重いので、全端末が書き出せる状態で止まってから行う。
  private static func stop(
    _ terminals: [TerminalID: HostedTerminal], until deadline: DispatchTime
  ) throws -> [(id: TerminalID, terminal: HostedTerminal.Suspended)] {
    var failure = Failure("a terminal does not stop")
    while true {
      let stopped = terminals.map(\.self).concurrentMap { id, terminal in
        (id: id, terminal: terminal.suspend(until: deadline))
      }
      if stopped.allSatisfy({ $0.terminal?.isReadyToHandOver == true }) {
        return stopped.compactMap { id, terminal in terminal.map { (id, $0) } }
      }
      stopped.forEach { $0.terminal?.resume() }
      // 期限の間際のやり直しでは、止められる端末も止め終えないので、やり直した理由のほうを残す。
      if stopped.allSatisfy({ $0.terminal != nil }) {
        failure = Failure("a terminal stays in a long sequence")
      }
      guard .now() < deadline else { throw failure }
      usleep(retryInterval)
    }
  }

  private static func simplifyScreen(of stopped: inout StoppedTerminal, _ id: TerminalID) throws {
    let encoding: ScreenEncoding?
    switch stopped.handover?.screen {
    case .copied(.snapshot, _): encoding = .vt
    case .copied(.vt, _): encoding = nil
    case .unreadable, nil: throw Failure("terminal \(id.rawValue) is unreadable without its screen")
    }
    stopped.handover = try stopped.terminal.handover(id, as: encoding)
  }

  private func unreadableTerminals(
    in file: FileHandle, of handover: Handover, at paths: TerminalHostPaths,
    expecting identity: String, until deadline: DispatchTime
  ) throws -> Set<TerminalID> {
    let report = Pipe()
    let writer = report.fileHandleForWriting
    let process = try executable.start(
      TerminalHostLaunch(
        paths: paths,
        mode: .check(handover: file.fileDescriptor, report: writer.fileDescriptor)),
      passing: [file.fileDescriptor, writer.fileDescriptor], expecting: identity)
    try writer.close()
    // 遅いのか、読めないのかを見分けられないので、時間切れでは画面の形を替えない。
    guard
      let (status, output) = try process.outputUntilExit(
        report.fileHandleForReading, upTo: Self.reportSizeLimit, until: deadline)
    else { throw Failure.readingTimedOut }
    let ids = Set(handover.terminals.map(\.id))
    var begun = Set<TerminalID>()
    var ended = Set<TerminalID>()
    let lines = String(bytes: output, encoding: .utf8) ?? ""
    for case let progress? in lines.split(separator: "\n").map(HandoverProgress.init) {
      switch progress {
      case .begin(let id) where ids.contains(id): begun.insert(id)
      case .end(let id) where ids.contains(id): ended.insert(id)
      case .begin, .end: break
      }
    }
    if status == 0, ended == ids { return [] }
    let unreadable = begun.subtracting(ended)
    guard !unreadable.isEmpty else {
      throw Failure("the new version cannot read the handover (status \(status))")
    }
    return unreadable
  }
}
