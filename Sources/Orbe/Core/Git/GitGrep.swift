import Foundation

enum GitGrep {
  static let environment = ["LC_ALL": "en_US.UTF-8"]

  static func arguments(pattern: String) -> [String] {
    [
      "grep", "--no-index", "--exclude-standard", "-z", "-n", "--no-column", "-I", "--no-color",
      "--no-full-name", "--no-textconv", "-P", "-e", pattern, "--", ".",
    ]
      + DefaultExcludes.directories.map { ":(exclude,glob)**/\($0)/**" }
      + DefaultExcludes.files.map { ":(exclude,glob)**/\($0)" }
      + DefaultExcludes.extensions.map { ":(exclude,glob)**/*.\($0)" }
  }

  struct Line: Equatable {
    let path: String
    let number: Int
    let text: String
  }

  struct Parser {
    private var pending = Data()
    private static let bom = Data([0xEF, 0xBB, 0xBF])

    mutating func feed(_ data: Data) -> [Line] {
      pending.append(data)
      guard data.contains(0x0A) else { return [] }
      var lines: [Line] = []
      var start = pending.startIndex
      while let pathEnd = pending[start...].firstIndex(of: 0),
        let numberEnd = pending[(pathEnd + 1)...].firstIndex(of: 0),
        let textEnd = pending[(numberEnd + 1)...].firstIndex(of: 0x0A)
      {
        let number = Int(GitRunner.lossyUTF8(pending[(pathEnd + 1)..<numberEnd])) ?? 0
        var text = pending[(numberEnd + 1)..<textEnd]
        if number == 1, text.starts(with: Self.bom) { text = text.dropFirst(Self.bom.count) }
        lines.append(
          Line(
            path: GitRunner.lossyUTF8(pending[start..<pathEnd]), number: number,
            text: GitRunner.lossyUTF8(text))
        )
        start = textEnd + 1
      }
      pending = Data(pending[start...])
      return lines
    }
  }

  enum Failure: Equatable, Sendable {
    case couldNotStart
    case refused(String)
  }

  static func failure(of output: GitRunner.Output) -> Failure? {
    switch output.ending {
    case .cancelled: return nil
    case .launchFailed: return .couldNotStart
    case .completed, .timedOut:
      guard output.status != 0, output.status != 1 else { return nil }
      let first = output.stderrText.split(separator: "\n").first.map(String.init)
      return .refused(first ?? "git grep \(output.status)")
    }
  }
}
