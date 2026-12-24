import Foundation
import OrbeJobCore

/// ジョブの知らせ、ワークスペースの削除とその前の確認を、ジョブへつなぐ。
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
    longestJobWait = { MainActor.assumeIsolated { runner.longestWaitNotice } }
    runner.onNotice = { [weak self] notice in
      guard let self, let notification = self.notification(for: notice) else { return }
      self.deliver(notification)
    }
    runner.onWaitEnded = { [weak attentionStore] in attentionStore?.waitEnded($0) }
  }
}

// MARK: - 知らせ

extension WindowController {
  /// 確認待ちの会話のタブを見ているか、ジョブのワークスペースが無ければ nil。
  private func notification(for notice: JobNotice) -> ChromeNotification? {
    if let wait = notice.wait, visibleTab?.harnessBody?.conversationId == wait.conversation {
      return nil
    }
    guard let workspace = workspaces.first(where: { $0.id == notice.job.workspace }) else {
      return nil
    }
    let status: L10nKey =
      switch notice.event {
      case .waitingInput: .menubarJobWaiting
      case .failed: .menubarJobFailed
      case .succeeded: .menubarJobDone
      }
    return ChromeNotification(
      content: .job(notice, status: localization.string(status)),
      settings: settingsStore.effective(override: workspace.settingsOverride))
  }

  /// 確認待ちを見落としたままにしないように、いちばん長く待っている 1 件を、
  /// 音を鳴らさずにもう一度知らせる。
  func remindOfJobWait() {
    guard let notice = longestJobWait?(), let notification = notification(for: notice) else {
      return
    }
    if let transient = attentionStore.transient, !transient.retracted,
      transient.jobNotice == notice
    {
      return
    }
    showTransient(notification)
  }
}
