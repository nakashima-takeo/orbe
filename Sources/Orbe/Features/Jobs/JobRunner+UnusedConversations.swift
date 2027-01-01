import Foundation
import OrbeJobCore
import os

enum ReferencedConversations {
  case known(Set<UUID>, since: Date)
  case notReady
  case unavailable(String)
  case unsavedChanges
  case failed(any Error)
}

extension JobRunner {
  func scheduleConversationCleanup() {
    guard phase == .ready, !isConversationCleanupScheduled else { return }
    isConversationCleanupScheduled = true
    Self.onMain { [weak self] in
      self?.isConversationCleanupScheduled = false
      self?.deleteUnusedConversations()
    }
  }

  func deleteUnusedConversations() {
    do {
      let candidates = try harness.savedConversations()
      switch referencedConversations() {
      case .known(let referenced, let since):
        try harness.delete(
          candidates.filter { $0.createdAt > since && !referenced.contains($0.id) }.map(\.id))
      case .notReady:
        Log.jobs.notice("unused conversations kept: job database not ready")
      case .unsavedChanges:
        Log.jobs.notice("unused conversations kept: unsaved changes")
      case .unavailable(let reason):
        Log.jobs.warning(
          "unused conversations kept: database unavailable (\(reason, privacy: .private))")
      case .failed(let error):
        Log.jobs.warning(
          """
          unused conversations kept: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
      }
    } catch {
      Log.jobs.warning(
        """
        failed to delete unused conversations: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  func referencedConversations() -> ReferencedConversations {
    switch phase {
    case .preparing: return .notReady
    case .unavailable(let reason): return .unavailable(reason)
    case .ready where isUnsaved: return .unsavedChanges
    case .ready:
      do {
        let (conversations, since) = try store.referencedConversations()
        return .known(conversations, since: since)
      } catch { return .failed(error) }
    }
  }
}
