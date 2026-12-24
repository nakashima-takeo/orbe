import Foundation
import OrbeJobCore

/// 参照するジョブの範囲。
enum JobScope: Equatable {
  case all
  case workspace(UUID)
  case job(JobKey)
}

/// 指定したワークスペースが無い。
struct JobWorkspaceMissing: Error, Equatable {}

/// 登録したものの参照。
extension JobRunner {
  func hasWorkspace(_ id: UUID) -> Bool { workspaceFolder(id) != nil }

  /// 無くなったワークスペースも、ジョブが残っていれば指定できる。
  func jobs(in scope: JobScope) throws -> [StoredJob] {
    try requireReady()
    switch scope {
    case .all: return try store.jobs()
    case .workspace(let id):
      let jobs = try store.jobs().filter { $0.key.workspace == id }
      guard !jobs.isEmpty || hasWorkspace(id) else { throw JobWorkspaceMissing() }
      return jobs
    case .job(let key):
      guard let job = try store.job(key) else { throw JobStoreError.notFound }
      return [job]
    }
  }
}
