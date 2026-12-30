import AppKit
import OrbeJobCore

extension WindowController {
  @MainActor
  func connectJobs(_ runner: JobRunner) {
    session.onWorkspaceRemoved = { workspace in
      MainActor.assumeIsolated { runner.removeWorkspace(workspace) }
    }
    session.onWorkspaceDirChanged = { MainActor.assumeIsolated { runner.reloadEventTriggers() } }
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
    session.isUsedByJobRun = { conversation in
      MainActor.assumeIsolated { runner.isUsing(conversation) }
    }
    runner.harness.onHubChange = { [weak self] in
      self?.rebindConversation($0)
      self?.session.notify(.chromeChanged)
    }
    runner.onRunsEnded = { [weak self] in self?.resumeConversationsAwaitingJobs() }
    runner.onRunResumed = { [weak self] run in
      self?.session.attention.runResumed(run)
      self?.resumeConversationsAwaitingJobs()
    }
    runner.whenReady { [weak self] in
      MainActor.assumeIsolated { self?.resumeConversationsAwaitingJobs() }
    }
  }
}

extension WindowController {
  func remindOfJobs(isFrontmost: Bool) {
    reportVisibility()
    session.attention.remindOfJobs(isFrontmost: isFrontmost)
  }

  func openConversation(of notice: JobNotice) {
    session.attention.markSeen(notice)
    guard !model.overlayMustStayOpen else { return }
    let conversations = notice.run.flatMap { try? jobConversations?($0) } ?? []
    let notified = conversations.filter { $0.id == notice.wait?.conversation }
    if openFirst(of: notified + conversations) == nil,
      let index = workspaces.firstIndex(where: { $0.id == notice.job.workspace })
    {
      session.switchWorkspace(to: index)
    }
    if model.overlay != .none { dismissPalette() }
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
      _ = controlFocusTab(tabId: existing.id)
    } else {
      guard let index = workspaces.firstIndex(where: { $0.id == conversation.workspace }),
        let folder = folder(of: conversation.id),
        let restored = session.restoreDormantHarnessTab(
          cwd: folder, conversationId: conversation.id, intoWorkspaceAt: index)
      else { return nil }
      tab = restored.tab
      session.select(.tab(tab), inWorkspaceAt: index)
    }
    MainActor.assumeIsolated {
      guard let body = tab.harnessBody, case .live(let hub) = body.binding,
        let inquiry = hub.currentInquiry
      else { return }
      body.requestFocusInquiry(preferredSessionId: inquiry.sessionId)
    }
    return tab
  }

  @MainActor
  private func rebindConversation(_ conversation: UUID) {
    guard let tab = store.tab(forHarnessConversationId: conversation), let body = tab.harnessBody,
      !body.isDormant, let index = store.workspaceIndex(of: tab)
    else { return }
    session.loadAndBindConversation(body: body, tab: tab, workspace: workspaces[index])
  }

  @MainActor
  private func resumeConversationsAwaitingJobs() {
    for body in store.allTabs().compactMap(\.tab.harnessBody)
    where body.isAwaitingJob && !session.isUsedByJobRun(body.conversationId) {
      rebindConversation(body.conversationId)
    }
    session.notify(.chromeChanged)
  }

  private func folder(of conversation: UUID) -> String? {
    MainActor.assumeIsolated {
      let id = conversation.uuidString
      return harnessHubRegistry.jobHub(for: id)?.cwd
        ?? harnessConversationStore.readOnlyCanonicalCwd(for: id)
    }
  }
}
