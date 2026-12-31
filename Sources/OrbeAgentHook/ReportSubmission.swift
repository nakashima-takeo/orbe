import Foundation
import OrbePaths
import OrbeTerminalWire

public enum ReportSubmission {
  public static let acceptanceLimit: TimeInterval = 0.5

  // 端末ホストは、報告を並べ終えてから接続を閉じる。
  public static func submit(_ report: Data, controlSocket: String) -> Bool {
    let reportSocket = TerminalHostPaths(controlSocket: controlSocket).reportSocket
    guard let descriptor = try? UnixSocket.connect(to: reportSocket) else { return false }
    let connection = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    guard (try? connection.write(contentsOf: report)) != nil, shutdown(descriptor, SHUT_WR) == 0
    else { return false }
    _ = try? connection.read(upToCount: 1)
    return true
  }
}
