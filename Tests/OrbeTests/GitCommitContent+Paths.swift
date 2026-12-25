@testable import Orbe

extension GitCommitContent {
  static func staged(_ paths: String...) -> Self {
    GitCommitContent(head: .movedByOwnWrite, staged: [:], unknown: Set(paths), stagingFirst: [])
  }

  static func staging(_ rows: [GitStatus.Row]) -> Self {
    GitCommitContent(head: .movedByOwnWrite, staged: [:], unknown: [], stagingFirst: rows)
  }

  @MainActor
  static func seen(_ status: GitStatus) -> Self {
    ScmOwnWrites().content(.build(status))
  }
}
