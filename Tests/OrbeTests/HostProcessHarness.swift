import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

final class HostProcess {
  static let openFileLimit = 32
  static let timeout: TimeInterval = 60

  private let process = Process()

  init(_ arguments: [String]) throws {
    let host = ControlProcess.executable("orbe-terminal-host").path
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments =
      ["-c", #"ulimit -S -n \#(Self.openFileLimit); exec "$0" "$@""#, host] + arguments
    process.environment = ControlProcess.childEnv(["CFFIXED_USER_HOME": TestScratch.caseDir.path])
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
  }

  var id: pid_t { process.processIdentifier }
  var isRunning: Bool { process.isRunning }

  var threadPriorities: [Int32] {
    var threads = [UInt64](repeating: 0, count: 256)
    let size = Int32(threads.count * MemoryLayout<UInt64>.stride)
    let filled = Int(proc_pidinfo(id, PROC_PIDLISTTHREADS, 0, &threads, size))
    return threads.prefix(filled / MemoryLayout<UInt64>.stride).compactMap { thread in
      var info = proc_threadinfo()
      let size = Int32(MemoryLayout<proc_threadinfo>.stride)
      return proc_pidinfo(id, PROC_PIDTHREADINFO, thread, &info, size) == size
        ? info.pth_priority : nil
    }
  }

  func signal(_ number: Int32) {
    if process.isRunning { kill(id, number) }
  }

  func waitForExit(file: StaticString = #filePath, line: UInt = #line)
    -> (reason: Process.TerminationReason, status: Int32)
  {
    pumpMain(until: { !isRunning }, timeout: Self.timeout, "端末ホストが終わる", file: file, line: line)
    return isRunning ? (.exit, -1) : (process.terminationReason, process.terminationStatus)
  }
}

extension HostPeer {
  static func reaching(
    _ socket: URL, file: StaticString = #filePath, line: UInt = #line
  ) throws -> HostPeer {
    var descriptor: Int32?
    pumpMain(
      until: {
        descriptor = try? UnixSocket.connect(to: socket.path)
        return descriptor != nil
      }, timeout: HostProcess.timeout, "端末ホストにつながる", file: file, line: line)
    return HostPeer(try XCTUnwrap(descriptor, file: file, line: line))
  }

  func waitForText(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(
      until: { text.contains(expected) }, timeout: HostProcess.timeout, "画面: \(text)",
      file: file, line: line)
  }
}

extension HostPeer {
  var swapAnswers: [HostMessage] {
    messages.filter { message in
      switch message {
      case .hello, .swapRefused: true
      default: false
      }
    }
  }

  var ghosttyCommit: String? {
    guard case .hello(let commit, _) = swapAnswers.first else { return nil }
    return commit
  }

  var version: String? {
    messages.reduce(nil) { version, message in
      if case .hello(_, let executable) = message { return executable }
      return version
    }
  }

  var state: TerminalState? {
    messages.lazy.compactMap { message in
      if case .state(let state) = message { return state }
      return nil
    }.first
  }
}

extension ShellLaunch {
  static let echo = sh("stty -echo; while read -t 300 line; do echo \"got $line\"; done")
}

extension OrbeTestCase {
  func startHostProcess(_ arguments: [String]) throws -> HostProcess {
    let host = try HostProcess(arguments)
    addTeardownBlock {
      host.signal(SIGKILL)
      _ = host.waitForExit()
    }
    return host
  }
}
