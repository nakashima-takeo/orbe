import Foundation

extension WindowController {
  @MainActor
  func connectJobs(_ runner: JobRunner) {
    onWorkspaceRemoved = { workspace in
      MainActor.assumeIsolated { runner.removeWorkspace(workspace) }
    }
    whenJobsReady = { body in MainActor.assumeIsolated { runner.whenReady(body) } }
    jobsToConfirm = { workspace in
      MainActor.assumeIsolated {
        HarnessCloseGate.WorkspaceJobs(
          running: runner.runsToConfirm(in: workspace), registered: runner.jobCount(in: workspace))
      }
    }
  }
}
