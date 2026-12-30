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
    jobWaitNotices = { MainActor.assumeIsolated { runner.waitNotices } }
    triggerProblemNotices = { MainActor.assumeIsolated { runner.triggerProblemNotices } }
    runner.onNotice = { [weak self] notice in
      guard let self else { return }
      if notice.wait != nil { refreshChrome() }
      guard let notification = self.notification(for: notice) else { return }
      self.session.attention.deliver(notification)
      switch notice.event {
      case .failed, .triggerProblem: self.missedJobNotices.add(notice)
      case .waitingInput, .succeeded: break
      }
    }
    missedJobNotices.onOperation = { [weak self] in self?.userOperated(with: $0) }
    runner.onWaitEnded = { [weak self] in
      self?.attentionStore.waitEnded($0)
      self?.refreshChrome()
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
      self?.missedJobNotices.notices.removeAll { $0.run == run }
      self?.resumeConversationsAwaitingJobs()
    }
    runner.whenReady { [weak self] in
      MainActor.assumeIsolated { self?.resumeConversationsAwaitingJobs() }
    }
  }
}

extension WindowController {
  var jobWaitRows: [JobWaitRow] {
    (jobWaitNotices?() ?? []).compactMap { notice in
      workspaces.first { $0.id == notice.job.workspace }
        .map { JobWaitRow(workspaceName: $0.name, notice: notice) }
    }
  }

  private func notification(
    for notice: JobNotice, others: Int = 0
  ) -> AttentionController.ChromeNotification? {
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
      case .triggerProblem(.stopped, _): .menubarJobStopped
      case .triggerProblem(.check, _): .menubarJobCheckFailed
      case .triggerProblem(.condition, _): .menubarJobConditionError
      }
    return AttentionController.ChromeNotification(
      content: .job(
        notice, status: localization.string(status),
        others: others == 0 ? nil : localization.format(.menubarJobOthers, others)),
      settings: settingsStore.effective(override: workspace.settingsOverride))
  }

  func remindOfJobs(isFrontmost: Bool) {
    guard shownPill == nil, !(isFrontmost && !isFullScreen && remindOfMissedNotice())
    else { return }
    let waits = (jobWaitNotices?() ?? []).lazy.compactMap { self.notification(for: $0) }
    waits.first.map(session.attention.showTransient)
  }

  private func userOperated(with event: NSEvent) {
    guard window.isKeyWindow, event.window === window, !isFullScreen else { return }
    if let shownPill {
      missedJobNotices.notices.removeAll { $0 == shownPill.jobNotice }
    } else {
      _ = remindOfMissedNotice()
    }
  }

  private func remindOfMissedNotice() -> Bool {
    let current = triggerProblemNotices?() ?? []
    let missed = missedJobNotices.notices.filter { notice in
      notification(for: notice) != nil
        && (!notice.isTriggerProblem
          || current.contains { $0.job == notice.job && $0.event == notice.event })
    }
    let problems = missed.filter(\.isTriggerProblem)
    let failures = missed.filter { !$0.isTriggerProblem }
    missedJobNotices.notices = problems.isEmpty ? [] : failures
    let first = problems.isEmpty ? failures : problems
    guard let latest = first.last,
      let reminder = notification(for: latest, others: first.count - 1)
    else { return false }
    session.attention.showTransient(reminder)
    return true
  }

  private var isFullScreen: Bool { window.styleMask.contains(.fullScreen) }

  private var shownPill: AttentionStore.Transient? {
    attentionStore.transient.flatMap { $0.isShowing ? $0 : nil }
  }
}

extension WindowController {
  func openConversation(of notice: JobNotice) {
    missedJobNotices.notices.removeAll { $0 == notice }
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
        let restored = restoreDormantHarnessTab(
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
    loadAndBindConversation(body: body, tab: tab, workspace: workspaces[index])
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
