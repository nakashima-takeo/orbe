import Foundation
import OrbeJobCore

/// ジョブの知らせと会話のタブ、ワークスペースの削除とその前の確認、worktree の掃除を、ジョブへつなぐ。
extension WindowController {
  @MainActor
  func connectJobs(_ runner: JobRunner) {
    onWorkspaceRemoved = { workspace in
      MainActor.assumeIsolated { runner.removeWorkspace(workspace) }
    }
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
      guard let self, let notification = self.notification(for: notice) else { return }
      self.deliver(notification)
      switch notice.event {
      case .failed, .triggerProblem:
        if !self.window.isKeyWindow { self.attentionStore.noteMissed(notice) }
      case .waitingInput, .succeeded: break
      }
    }
    runner.onWaitEnded = { [weak attentionStore] in attentionStore?.waitEnded($0) }
    isUsedByJobRun = { conversation in MainActor.assumeIsolated { runner.isUsing(conversation) } }
    runner.harness.onHubChange = { [weak self] in
      self?.rebindConversation($0)
      self?.refreshChrome()
    }
    runner.onRunsEnded = { [weak self] in self?.resumeConversationsAwaitingJobs() }
    runner.onRunResumed = { [weak self] run in
      self?.attentionStore.missedJobNotices.removeAll { $0.run == run }
      self?.resumeConversationsAwaitingJobs()
    }
    runner.whenReady { [weak self] in
      MainActor.assumeIsolated { self?.resumeConversationsAwaitingJobs() }
    }
  }
}

// MARK: - 知らせ

extension WindowController {
  /// 確認待ちの会話のタブを見ているか、ジョブのワークスペースが無ければ nil。
  /// `others` は、ほかに同じ知らせが何件あるか。
  private func notification(for notice: JobNotice, others: Int = 0) -> ChromeNotification? {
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
    return ChromeNotification(
      content: .job(
        notice, status: localization.string(status),
        others: others == 0 ? nil : localization.format(.menubarJobOthers, others)),
      settings: settingsStore.effective(override: workspace.settingsOverride))
  }

  /// 見落としたままにしないように、気づかれていないきっかけの問題か、気づかれていない失敗か、いちばん長く待っている確認待ちを、
  /// 音を鳴らさずにもう一度知らせる。ほかの知らせのピルが出ている間は替えない。
  ///
  /// 問題と失敗は 1 回だけ出し直すので、ロック画面の裏で消えないように、Orbe が前面のときだけ出す。確認待ちは何度でも出し直すので、後にする。
  /// 問題を失敗より先にするのは、直すまで、その後の起動もすべて失われるため。
  func remindOfJobs(isFrontmost: Bool) {
    let showing = attentionStore.transient.flatMap { $0.isShowing ? $0 : nil }
    let missed = missedJobNotices()
    let problems = missed.filter(\.isTriggerProblem)
    let failures = missed.filter { !$0.isTriggerProblem }
    let first = problems.isEmpty ? failures : problems
    if isFrontmost, let latest = first.last, showing == nil || showing?.jobNotice == latest,
      let notification = notification(for: latest, others: first.count - 1)
    {
      attentionStore.missedJobNotices = problems.isEmpty ? [] : failures
      return showTransient(notification)
    }
    guard showing == nil else { return }
    let waits = (jobWaitNotices?() ?? []).lazy.compactMap { self.notification(for: $0) }
    waits.first.map(showTransient)
  }

  /// 気づかれていない問題と失敗のうち、今も知らせられるもの。直った問題は除く。
  private func missedJobNotices() -> [JobNotice] {
    let problems = triggerProblemNotices?() ?? []
    return attentionStore.missedJobNotices.filter { notice in
      notification(for: notice) != nil
        && (!notice.isTriggerProblem
          || problems.contains { $0.job == notice.job && $0.event == notice.event })
    }
  }
}

// MARK: - 会話のタブ

extension WindowController {
  /// 知らせのピルから、ジョブの会話へ移る。開ける会話が無ければ、ジョブのワークスペースへ移る。
  func openConversation(of notice: JobNotice) {
    guard !model.overlayMustStayOpen else { return }
    let conversations = notice.run.flatMap { try? jobConversations?($0) } ?? []
    if openFirst(of: conversations) == nil,
      let index = workspaces.firstIndex(where: { $0.id == notice.job.workspace })
    {
      switchWorkspace(to: index)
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

  /// 開ける最初の会話のタブを選ぶ。タブが無ければ 1 枚作る。開ける会話が無ければ nil。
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
      select(.tab(tab), inWorkspaceAt: index)
    }
    MainActor.assumeIsolated {
      guard let body = tab.harnessBody, case .live(let hub) = body.binding,
        let inquiry = hub.currentInquiry
      else { return }
      body.requestFocusInquiry(preferredSessionId: inquiry.sessionId)
    }
    return tab
  }

  /// タブで開いている会話を、今の状態に合わせてつなぎ直す。
  @MainActor
  private func rebindConversation(_ conversation: UUID) {
    guard let tab = store.tab(forHarnessConversationId: conversation), let body = tab.harnessBody,
      !body.isDormant, let index = store.workspaceIndex(of: tab)
    else { return }
    loadAndBindConversation(body: body, tab: tab, workspace: workspaces[index])
  }

  /// 使っていた実行が終わった会話を、普通の会話としてつなぎ、休んでいるタブなら件数に入れる。
  @MainActor
  private func resumeConversationsAwaitingJobs() {
    for body in workspaces.flatMap(\.tabs).compactMap(\.harnessBody)
    where body.isAwaitingJob && !isUsedByJobRun(body.conversationId) {
      rebindConversation(body.conversationId)
    }
    refreshChrome()
  }

  /// 会話の動くフォルダ。つながっても保存されてもいない会話なら nil。
  private func folder(of conversation: UUID) -> String? {
    MainActor.assumeIsolated {
      let id = conversation.uuidString
      return harnessHubRegistry.jobHub(for: id)?.cwd
        ?? harnessConversationStore.readOnlyCanonicalCwd(for: id)
    }
  }
}
