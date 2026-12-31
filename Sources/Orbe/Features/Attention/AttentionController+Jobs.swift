import Foundation
import OrbeJobCore

extension AttentionController {
  @MainActor
  func connect(_ runner: JobRunner) {
    conversationWaits = { MainActor.assumeIsolated { runner.conversationWaits } }
    conversationStatus = { conversation in
      MainActor.assumeIsolated { runner.harness.status(of: conversation) }
    }
    triggerProblemNotices = { MainActor.assumeIsolated { runner.triggerProblemNotices } }
    jobSummary = { MainActor.assumeIsolated { runner.jobSummary() } }
    listedJobs = { MainActor.assumeIsolated { runner.listedJobs() } }
    runner.onJobsChanged = { [weak self] in self?.setNeedsJobsRefresh() }
    runner.onNotice = { [weak self] in self?.receive($0) }
    runner.onRunResumed = { [weak self] run in
      self?.missedNotices.removeAll { $0.run == run }
    }
  }

  func waitBegan(_ wait: ConversationWait) { notification(for: wait).map(deliver) }

  func waitEnded(_ wait: ConversationWait) { list.waitEnded(wait) }

  func remindOfJobs(isFrontmost: Bool) {
    guard
      shownPill == nil, !(isFrontmost && !visibility.isFullScreen && remindOfMissedNotice())
    else { return }
    let waits = conversationWaits().lazy.compactMap { self.notification(for: $0) }
    waits.first.map(showTransient)
  }

  var awaitsOperation: Bool {
    !missedNotices.isEmpty || visibleTab?.agentState == "done"
      || visibleTab?.hasHeldRequest == true
  }

  func userOperated() {
    if visibleTab?.hasHeldRequest == true { setNeedsRefresh() }
    visibleTab?.consumeDoneState()
    guard visibility.isKey, !visibility.isFullScreen else { return }
    if let shownPill {
      missedNotices.removeAll { $0 == shownPill.jobNotice }
    } else {
      _ = remindOfMissedNotice()
    }
  }

  func markSeen(_ notice: JobNotice) { missedNotices.removeAll { $0 == notice } }

  var jobWaitRows: [AttentionRow] {
    conversationWaits().compactMap { wait in
      workspace(of: wait.job).map { row(for: wait, in: $0) }
    }
  }

  private func row(for wait: ConversationWait, in workspace: Workspace) -> AttentionRow {
    let status = conversationStatus(wait.conversation)
    return AttentionRow(
      source: .job(wait),
      workspaceName: workspace.name,
      title: wait.name,
      state: "waiting",
      message: status?.state == "waiting" ? status?.message?.resolve(with: localization) : nil,
      stateChangedAt: wait.since,
      inquiryCount: status?.inquiryCount ?? 0)
  }

  private func receive(_ notice: JobNotice) {
    guard let notification = notification(for: notice) else { return }
    deliver(notification)
    switch notice.event {
    case .failed, .triggerProblem: missedNotices = missedNotices.filter { $0 != notice } + [notice]
    case .waitingInput, .succeeded: break
    }
  }

  private func workspace(of job: JobKey) -> Workspace? {
    store.workspaces.first { $0.id == job.workspace }
  }

  private func notification(for wait: ConversationWait) -> ChromeNotification? {
    JobNotice(wait).flatMap { notification(for: $0) }
  }

  private func notification(for notice: JobNotice, others: Int = 0) -> ChromeNotification? {
    if let wait = notice.wait, watchedTab?.harnessBody?.conversationId == wait.conversation {
      return nil
    }
    guard let workspace = workspace(of: notice.job) else { return nil }
    let status: L10nKey =
      switch notice.event {
      case .waitingInput: .menubarJobWaiting
      case .failed: .menubarJobFailed
      case .succeeded: .menubarJobDone
      case .triggerProblem(let problem, _): problem.label
      }
    return ChromeNotification(
      content: .job(
        notice, status: localization.string(status),
        others: others == 0 ? nil : localization.format(.menubarJobOthers, others)),
      settings: settings.effective(override: workspace.settingsOverride))
  }

  private func remindOfMissedNotice() -> Bool {
    let current = triggerProblemNotices()
    let missed = missedNotices.filter { notice in
      notification(for: notice) != nil
        && (!notice.isTriggerProblem
          || current.contains { $0.job == notice.job && $0.event == notice.event })
    }
    let problems = missed.filter(\.isTriggerProblem)
    let failures = missed.filter { !$0.isTriggerProblem }
    missedNotices = problems.isEmpty ? [] : failures
    let first = problems.isEmpty ? failures : problems
    guard let latest = first.last,
      let reminder = notification(for: latest, others: first.count - 1)
    else { return false }
    showTransient(reminder)
    return true
  }

  private var shownPill: AttentionStore.Transient? {
    list.transient.flatMap { $0.isShowing ? $0 : nil }
  }
}
