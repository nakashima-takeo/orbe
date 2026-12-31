import Foundation
import OrbeJobCore

extension SessionController {
  @MainActor
  func connectJobs(_ runner: JobRunner) {
    onWorkspaceRemoved = { workspace in
      MainActor.assumeIsolated { runner.removeWorkspace(workspace) }
    }
    onWorkspaceDirChanged = { MainActor.assumeIsolated { runner.reloadEventTriggers() } }
    foldersUsedByJobs = { MainActor.assumeIsolated { runner.foldersInUse() } }
    whenJobsReady = { body in MainActor.assumeIsolated { runner.whenReady(body) } }
    jobsToConfirm = { workspace in
      MainActor.assumeIsolated {
        HarnessCloseGate.WorkspaceJobs(
          running: runner.runsToConfirm(in: workspace), registered: runner.jobCount(in: workspace))
      }
    }
    jobConversations = { run in
      try MainActor.assumeIsolated { try runner.conversationsToOpen(of: run) }
    }
    conversationsHeldByJobs = { MainActor.assumeIsolated { runner.conversationsAwaitingAnswers } }
    isUsedByJobRun = { conversation in
      MainActor.assumeIsolated { runner.isUsing(conversation) }
    }
    runner.onWaitBegan = { [weak self] in self?.conversationWaitBegan($0) }
    runner.onWaitUpdated = { [weak self] in self?.notify(.chromeChanged) }
    runner.onWaitEnded = { [weak self] in
      self?.attention.waitEnded($0)
      self?.notify(.chromeChanged)
    }
    runner.harness.onHubChange = { [weak self] in
      self?.rebindConversation($0)
      self?.notify(.chromeChanged)
    }
    runner.whenReady { [weak self, weak runner] in
      MainActor.assumeIsolated {
        runner?.onConversationsReleased = { self?.conversationsReleased(usedByEndedRuns: $0) }
        self?.resumeConversationsAwaitingJobs()
      }
    }
  }

  @MainActor
  private func conversationWaitBegan(_ wait: ConversationWait) {
    // 先に知らせる。前面の workspace にタブが無いと、開いたタブを見ているとみなして、知らせが出ない。
    attention.waitBegan(wait)
    openTabInBackground(for: wait)
    notify(.chromeChanged)
  }

  func controlOpenConversation(
    _ conversations: [StepConversation]
  ) -> Result<[String: Any], ControlError> {
    guard let (conversation, tab) = openFirst(of: conversations) else {
      return .failure(ControlError(code: -32000, message: "no conversation can be opened"))
    }
    return .success([
      "ok": true, "runId": conversation.step.run.uuidString, "stepId": conversation.step.step,
      "conversationId": conversation.id.uuidString, "tabId": tab.id,
    ])
  }

  func openFirst(
    of conversations: [StepConversation]
  ) -> (conversation: StepConversation, tab: WorkspaceTab)? {
    for conversation in conversations {
      if let tab = tab(for: conversation) { return (conversation, tab) }
    }
    return nil
  }

  private func tab(for conversation: StepConversation) -> WorkspaceTab? {
    let tab: WorkspaceTab
    if let existing = store.tab(forHarnessConversationId: conversation.id) {
      tab = existing
      select(existing)
    } else {
      guard let added = addDormantTab(for: conversation.id, to: conversation.workspace)
      else { return nil }
      tab = added.tab
      select(.tab(tab), inWorkspaceAt: added.workspaceIndex)
    }
    MainActor.assumeIsolated {
      guard let body = tab.harnessBody, case .live(let hub) = body.binding,
        let inquiry = hub.currentInquiry
      else { return }
      body.requestFocusInquiry(preferredSessionId: inquiry.sessionId)
    }
    return tab
  }
}
