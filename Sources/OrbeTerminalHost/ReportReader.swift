import Foundation
import OrbeTerminalWire

enum ReportReader {
  private static let timeLimit = Duration.milliseconds(500)
  private static let chunkSize = 64 * 1024

  static func read(from descriptor: Int32) -> Data? {
    let deadline = SuspendingClock.now + timeLimit
    _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    var report = Data()
    var chunk = [UInt8](repeating: 0, count: chunkSize)
    while true {
      // 端末ホストが止められていた間に期限を過ぎても、届いている分は読む。
      let isLate = SuspendingClock.now >= deadline
      let count = Darwin.read(descriptor, &chunk, chunk.count)
      if count == 0 { return report }
      if count > 0 {
        report += chunk[..<count]
        guard report.count <= AgentHookReport.sizeLimit else { return nil }
      } else if errno == EAGAIN {
        guard !isLate else { return nil }
        waitUntilReadable(descriptor, until: deadline)
      } else if errno != EINTR {
        return nil
      }
    }
  }

  private static func waitUntilReadable(
    _ descriptor: Int32, until deadline: SuspendingClock.Instant
  ) {
    var target = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
    let milliseconds = (deadline - SuspendingClock.now) / .milliseconds(1)
    _ = poll(&target, 1, Int32(max(0, milliseconds.rounded(.up))))
  }
}
