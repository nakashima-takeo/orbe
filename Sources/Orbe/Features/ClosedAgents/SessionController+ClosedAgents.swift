import Foundation
import OrbeSessionLog
import os

extension SessionController {
  func makeClosedAgentRecords() -> ClosedAgentRecords {
    ClosedAgentRecords { [weak self] in self?.notify(.closedAgentRecordsChanged) }
  }

  func loadClosedAgentRecords() {
    let closed = SessionLogQuery.closedNotPresent(events: sessionLog.events, present: [])
    closedAgentRecords.load(closed.map(ClosedAgentRecords.Request.init))
    for conversation in closedConversations() { _ = sentMessages(of: conversation) }
  }

  func refreshClosedAgentRecords() {
    closedAgentRecords.refresh(
      closedAgentsSnapshot().closedEvents.map(ClosedAgentRecords.Request.init))
  }

  func closedAgentItems() -> [ClosedAgentItem]? {
    guard closedAgentRecords.isLoaded else { return nil }
    var snapshot = closedAgentsSnapshot()
    snapshot.closedConversations = closedConversations()
    snapshot.openConversationIds = store.openHarnessConversationIds
    snapshot.workspaceId = current.id
    return snapshot.items(
      record: closedAgentRecords.record(of:), sentMessages: sentMessages(of:))
  }

  private func closedAgentsSnapshot() -> ClosedAgentsSnapshot {
    ClosedAgentsSnapshot(
      events: sessionLog.events, present: store.presentSessionIds, rootPath: current.rootPath)
  }

  private func closedConversations() -> [HarnessConversationSummary] {
    MainActor.assumeIsolated {
      do {
        return try harnessRuntime.conversationStore.listConversations(restorableOnly: true)
      } catch {
        Log.harness.error(
          """
          failed to list closed conversations: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
        return []
      }
    }
  }

  private func sentMessages(
    of conversation: HarnessConversationSummary
  ) -> AgentRecordLookup<SentMessages> {
    closedAgentRecords.sentMessages(of: conversation) {
      MainActor.assumeIsolated {
        do {
          let messages = try harnessRuntime.conversationStore.sentMessages(in: conversation.id)
          return messages.map(AgentRecordLookup.found) ?? .absent
        } catch {
          Log.harness.error(
            """
            failed to read sent messages of \(conversation.id, privacy: .public): \
            \(Log.errorSummary(error), privacy: .public) \
            (\(String(describing: error), privacy: .private))
            """)
          return .unavailable
        }
      }
    }
  }
}
