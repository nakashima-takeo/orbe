import AppKit
import OrbeJobCore

extension WindowController {
  func remindOfJobs(isFrontmost: Bool) {
    reportVisibility()
    session.attention.remindOfJobs(isFrontmost: isFrontmost)
  }

  func openConversation(of notice: JobNotice) {
    session.attention.markSeen(notice)
    guard !model.overlayMustStayOpen else { return }
    let conversations = notice.run.flatMap { try? session.jobConversations?($0) } ?? []
    let notified = conversations.filter { $0.id == notice.wait?.conversation }
    if session.openFirst(of: notified + conversations) == nil,
      let index = workspaces.firstIndex(where: { $0.id == notice.job.workspace })
    {
      session.switchWorkspace(to: index)
    }
    if model.overlay != .none { dismissPalette() }
  }

  func controlOpenConversation(
    _ conversations: [StepConversation]
  ) -> Result<[String: Any], ControlError> {
    guard let (conversation, tab) = session.openFirst(of: conversations) else {
      return .failure(ControlError(code: -32000, message: "no conversation can be opened"))
    }
    return .success([
      "ok": true, "runId": conversation.step.run.uuidString, "stepId": conversation.step.step,
      "conversationId": conversation.id.uuidString, "tabId": tab.id,
    ])
  }
}
