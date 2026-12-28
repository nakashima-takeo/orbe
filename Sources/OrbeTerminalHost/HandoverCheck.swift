import Foundation
import OrbeTerminalCore
import Synchronization

enum HandoverProgress {
  case begin(TerminalID)
  case end(TerminalID)

  // 違う版の端末ホストが読むので、公開した後は変えられない。
  var line: String {
    switch self {
    case .begin(let id): "begin \(id.rawValue)\n"
    case .end(let id): "end \(id.rawValue)\n"
    }
  }

  init?(line: Substring) {
    let words = line.split(separator: " ")
    guard words.count == 2, let id = Int(words[1]).map(TerminalID.init) else { return nil }
    switch words[0] {
    case "begin": self = .begin(id)
    case "end": self = .end(id)
    default: return nil
    }
  }
}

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
        try report.write(contentsOf: Data(HandoverProgress.begin(terminal.id).line.utf8))
        _ = try TerminalScreen(restoring: terminal)
        try report.write(contentsOf: Data(HandoverProgress.end(terminal.id).line.utf8))
      } catch {
        hasFailed.store(true, ordering: .relaxed)
      }
    }
    return !hasFailed.load(ordering: .relaxed)
  }
}
