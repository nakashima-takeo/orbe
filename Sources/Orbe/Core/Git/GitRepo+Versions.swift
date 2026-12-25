import Foundation

enum GitVersionText: Equatable {
  case present(Data)
  case submodule(String)
  case absent
  case failed
}

extension GitRepo {
  func version(
    of relativePath: String, atCommit commit: String,
    completion: @escaping (GitVersionText) -> Void
  ) {
    treeEntries(at: commit, relativePaths: [relativePath]) { [self] entries in
      guard let entries else { return completion(.failed) }
      switch entries.values.first {
      case .file(let oid)?:
        blob(oid: oid, relativePath: relativePath) { data in
          completion(data.map(GitVersionText.present) ?? .failed)
        }
      case .submodule(let commit)?: completion(.submodule(commit))
      case .intentToAdd?, nil: completion(.absent)
      }
    }
  }
}
