#if DEBUG
  import Foundation

  struct FixtureGit {
    struct Failure: Error {
      let arguments: [String]
      let stderr: String
    }

    let directory: URL

    func callAsFunction(_ arguments: [String]) throws {
      let output = GitRunner.shared.runSync(arguments, cwd: directory.path)
      guard output.isSuccess else {
        throw Failure(
          arguments: arguments, stderr: String(bytes: output.stderr, encoding: .utf8) ?? "")
      }
    }
  }
#endif
