import AppKit
import OrbeJobCore

extension WindowController {
  func remindOfJobs(isFrontmost: Bool) {
    reportVisibility()
    session.attention.remindOfJobs(isFrontmost: isFrontmost)
  }

  func openConversation(of notice: JobNotice) {
    session.attention.markSeen(notice)
    openConversation(notice.wait?.conversation, of: notice.run, in: notice.job.workspace)
  }

  func openJob(_ job: ListedJob) {
    if case .waiting(let wait) = job.state { openConversation(of: wait) } else { askAI(about: job) }
  }

  private func askAI(about job: ListedJob) {
    guard !model.overlayMustStayOpen,
      let index = workspaces.firstIndex(where: { $0.id == job.key.workspace })
    else { return }
    let isOpened = MainActor.assumeIsolated {
      session.openConversation(withDraft: job.draft(localization), inWorkspaceAt: index)
    }
    if isOpened { dismissPalette() }
  }

  func openConversation(of wait: ConversationWait) {
    openConversation(wait.conversation, of: wait.run, in: wait.job.workspace)
  }

  private func openConversation(_ first: UUID?, of run: UUID?, in workspace: UUID) {
    guard !model.overlayMustStayOpen else { return }
    let conversations = run.flatMap { try? session.jobConversations?($0) } ?? []
    if session.openFirst(of: conversations.filter { $0.id == first } + conversations) == nil,
      let index = workspaces.firstIndex(where: { $0.id == workspace })
    {
      session.switchWorkspace(to: index)
    }
    if model.overlay != .none { dismissPalette() }
  }
}
