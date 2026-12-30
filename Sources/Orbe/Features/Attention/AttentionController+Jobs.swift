import Foundation
import OrbeJobCore

extension AttentionController {
  @MainActor
  func connect(_ runner: JobRunner) {
    jobWaitNotices = { MainActor.assumeIsolated { runner.waitNotices } }
    triggerProblemNotices = { MainActor.assumeIsolated { runner.triggerProblemNotices } }
    runner.onNotice = { [weak self] in self?.receive($0) }
    runner.onWaitEnded = { [weak self] in
      self?.list.waitEnded($0)
      self?.setNeedsRefresh()
    }
  }

  func remindOfJobs(isFrontmost: Bool) {
    guard
      shownPill == nil, !(isFrontmost && !visibility.isFullScreen && remindOfMissedNotice())
    else { return }
    let waits = jobWaitNotices().lazy.compactMap { self.notification(for: $0) }
    waits.first.map(showTransient)
  }

  func userOperated() {
    guard visibility.isKey, !visibility.isFullScreen else { return }
    if let shownPill {
      missedNotices.removeAll { $0 == shownPill.jobNotice }
    } else {
      _ = remindOfMissedNotice()
    }
  }

  func markSeen(_ notice: JobNotice) { missedNotices.removeAll { $0 == notice } }

  func runResumed(_ run: UUID) { missedNotices.removeAll { $0.run == run } }

  var jobWaitRows: [JobWaitRow] {
    jobWaitNotices().compactMap { notice in
      workspace(of: notice).map { JobWaitRow(workspaceName: $0.name, notice: notice) }
    }
  }

  private func receive(_ notice: JobNotice) {
    if notice.wait != nil { setNeedsRefresh() }
    guard let notification = notification(for: notice) else { return }
    deliver(notification)
    switch notice.event {
    case .failed, .triggerProblem: missedNotices = missedNotices.filter { $0 != notice } + [notice]
    case .waitingInput, .succeeded: break
    }
  }

  private func workspace(of notice: JobNotice) -> Workspace? {
    store.workspaces.first { $0.id == notice.job.workspace }
  }

  private func notification(for notice: JobNotice, others: Int = 0) -> ChromeNotification? {
    if let wait = notice.wait, visibleTab?.harnessBody?.conversationId == wait.conversation {
      return nil
    }
    guard let workspace = workspace(of: notice) else { return nil }
    let status: L10nKey =
      switch notice.event {
      case .waitingInput: .menubarJobWaiting
      case .failed: .menubarJobFailed
      case .succeeded: .menubarJobDone
      case .triggerProblem(.stopped, _): .menubarJobStopped
      case .triggerProblem(.check, _): .menubarJobCheckFailed
      case .triggerProblem(.condition, _): .menubarJobConditionError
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
