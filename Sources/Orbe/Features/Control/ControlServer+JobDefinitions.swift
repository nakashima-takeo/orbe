import Foundation

/// ジョブの登録と確認の動詞。
extension ControlServer {
  @MainActor
  static func listJobs(_ jobs: JobRunner, _ p: ControlParams) throws -> [String: Any] {
    let scope = try p.optionalWorkspaceId().map(JobScope.workspace) ?? .all
    return ["jobs": try jobs.jobs(in: scope).map { summary(of: $0, in: jobs) }]
  }

  @MainActor
  private static func summary(of job: StoredJob, in jobs: JobRunner) -> [String: Any] {
    var summary: [String: Any] = [
      "workspaceId": job.key.workspace.uuidString,
      "workspaceExists": jobs.hasWorkspace(job.key.workspace), "jobId": job.key.id,
      "version": job.version, "enabled": job.isEnabled,
    ]
    switch job.definition {
    case .success(let definition): summary["name"] = definition.name
    case .failure(let error): summary["error"] = error.reason
    }
    return summary
  }
}
