import Foundation
import OrbeJobCore

enum ReferencedConversations: Equatable {
  case known(Set<UUID>, since: Date)
  case unknown(String)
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
      case .unknown(let reason):
        NSLog("%@", "[jobs] unused conversations are kept: \(reason)")
      }
    } catch { NSLog("%@", "[jobs] failed to delete unused conversations: \(error)") }
  }

  func referencedConversations() -> ReferencedConversations {
    switch phase {
    case .preparing: return .unknown("the job database is not ready")
    case .unavailable(let reason): return .unknown(reason)
    case .ready where isUnsaved: return .unknown("some changes are not saved yet")
    case .ready:
      do {
        let (conversations, since) = try store.referencedConversations()
        return .known(conversations, since: since)
      } catch { return .unknown("\(error)") }
    }
  }
}
