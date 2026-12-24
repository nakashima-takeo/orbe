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
    longestJobWait = { MainActor.assumeIsolated { runner.longestWaitNotice } }
    runner.onNotice = { [weak self] notice in
      guard let self, let notification = self.notification(for: notice) else { return }
      self.deliver(notification)
    }
    runner.onWaitEnded = { [weak attentionStore] in attentionStore?.waitEnded($0) }
    isUsedByJobRun = { conversation in MainActor.assumeIsolated { runner.isUsing(conversation) } }
    runner.harness.onHubChange = { [weak self] in
      self?.rebindConversation($0)
      self?.refreshChrome()
    }
    runner.onRunsEnded = { [weak self] in self?.resumeConversationsAwaitingJobs() }
    runner.whenReady { [weak self] in
      MainActor.assumeIsolated { self?.resumeConversationsAwaitingJobs() }
    }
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

// MARK: - 会話のタブ

extension WindowController {
  /// 知らせのピルから、ジョブの会話へ移る。開ける会話が無ければ、ジョブのワークスペースへ移る。
  func openConversation(of notice: JobNotice) {
    guard !model.overlayMustStayOpen else { return }
    let conversations = (try? jobConversations?(notice.run)) ?? []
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
