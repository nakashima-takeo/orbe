import Foundation
import OrbeTerminalCore
import Synchronization

public enum HandoverCheck {
  private static let timeLimit: UInt32 = 30

  public static func run(handover: Int32, report: Int32) -> Never {
    // 読み込みが途中で進まなくなっても終わるよう、プロセスごと終わらせる。
    alarm(timeLimit)
    let isReadable = readsEveryScreen(
      in: FileHandle(fileDescriptor: handover, closeOnDealloc: true),
      reportingTo: FileHandle(fileDescriptor: report, closeOnDealloc: true))
    exit(isReadable ? EXIT_SUCCESS : EXIT_FAILURE)
  }

  static func readsEveryScreen(in file: FileHandle, reportingTo report: FileHandle) -> Bool {
    guard let terminals = Handover(readingFrom: file)?.terminals else { return false }
    let hasFailed = Atomic(false)
    DispatchQueue.concurrentPerform(iterations: terminals.count) { index in
      let terminal = terminals[index]
      do {
        try report.write(contentsOf: Data("begin \(terminal.id.rawValue)\n".utf8))
        _ = try TerminalScreen(restoring: terminal)
        try report.write(contentsOf: Data("end \(terminal.id.rawValue)\n".utf8))
      } catch {
        hasFailed.store(true, ordering: .relaxed)
      }
    }
    return !hasFailed.load(ordering: .relaxed)
  }
}
