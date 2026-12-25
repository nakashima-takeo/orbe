import Foundation

extension GitRunner {
  static func lossyUTF8(_ bytes: Data) -> String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: bytes, as: UTF8.self)
  }

  struct Output {
    let status: Int32
    let stdout: Data
    let stderr: Data
    let ending: Ending
    let exited: Bool

    var timedOut: Bool { ending == .timedOut }
    var stdoutText: String { GitRunner.lossyUTF8(stdout) }
    var stderrText: String { GitRunner.lossyUTF8(stderr) }
    var isSuccess: Bool { status == 0 }
  }

  enum Ending: Equatable {
    case completed
    case timedOut
    case cancelled
    case launchFailed
  }
}
