import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class GrepGate {
  private let fifo: String
  private let watchdog: Process
  private var held: Int32?

  convenience init(_ repo: TempGitRepo) throws {
    try self.init(directory: repo.dir) { repo.git(["config", "core.excludesFile", $0]).isSuccess }
  }

  init(directory: URL, configure: (String) -> Bool) throws {
    fifo =
      directory.deletingLastPathComponent()
      .appendingPathComponent("orbe-gate-\(UUID().uuidString)").path
    guard mkfifo(fifo, 0o600) == 0 else { throw POSIXError(.EIO) }
    watchdog = Process()
    watchdog.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
    watchdog.arguments = [
      "-e",
      "use Fcntl; sleep 60; for (1..50) { sysopen(my $f, $ARGV[0], O_WRONLY|O_NONBLOCK) or last; close $f }",
      fifo,
    ]
    try watchdog.run()
    XCTAssertTrue(configure(fifo))
  }

  static var isGrepRunning: Bool {
    let pgrep = Process()
    pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    pgrep.arguments = ["-P", String(getpid()), "-f", "grep --no-index"]
    pgrep.standardOutput = FileHandle.nullDevice
    guard (try? pgrep.run()) != nil else { return false }
    pgrep.waitUntilExit()
    return pgrep.terminationStatus == 0
  }

  static var grepPriority: Int? {
    let pgrep = Process()
    pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    pgrep.arguments = ["-P", String(getpid()), "-f", "grep --no-index"]
    let pids = Pipe()
    pgrep.standardOutput = pids
    guard (try? pgrep.run()) != nil else { return nil }
    pgrep.waitUntilExit()
    let pid = String(bytes: pids.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
      .split(separator: "\n").first
    guard let pid else { return nil }
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-o", "pri=", "-p", String(pid)]
    let out = Pipe()
    ps.standardOutput = out
    guard (try? ps.run()) != nil else { return nil }
    ps.waitUntilExit()
    return String(bytes: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
      .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  func open(timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(sleepUntil(timeout) { release() }, "門で待つ git がいない", file: file, line: line)
    hold()
  }

  func close() {
    hold()
    let empty = fifo + ".empty"
    FileManager.default.createFile(atPath: empty, contents: Data())
    rename(empty, fifo)
    if let held { Darwin.close(held) }
    held = nil
    watchdog.terminate()
  }

  private func hold() {
    guard held == nil else { return }
    let fd = Darwin.open(fifo, O_RDWR)
    if fd >= 0 { held = fd }
  }

  private func release() -> Bool {
    let fd = Darwin.open(fifo, O_WRONLY | O_NONBLOCK)
    guard fd >= 0 else { return false }
    Darwin.close(fd)
    return true
  }
}
