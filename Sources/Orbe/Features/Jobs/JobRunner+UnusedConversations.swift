import Foundation
import OrbeJobCore

/// 履歴の試行が使っている会話。
enum ReferencedConversations: Equatable {
  /// `since` は、履歴を持ち始めた時刻。それより前に作られた会話を使った試行があったかは、この履歴からは分からない。
  case known(Set<UUID>, since: Date)
  /// 得られなかった理由。
  case unknown(String)
}

/// 履歴のどの試行も使っていない、ジョブの会話を消す。
extension JobRunner {
  /// 保存の途中でも呼べるように、消すのは後にする。
  func scheduleConversationCleanup() {
    guard phase == .ready, !isConversationCleanupScheduled else { return }
    isConversationCleanupScheduled = true
    Self.onMain { [weak self] in
      self?.isConversationCleanupScheduled = false
      self?.deleteUnusedConversations()
    }
  }

  /// 使っている会話を取り違えると、残すべき会話が消えて戻らない。分からないことが 1 つでもあれば、1 件も消さない。
  /// 候補は、使っている会話より先に取る。会話は、ID を試行に保存した後に作るので、候補にある使用中の会話は、必ず後の一覧にも入る。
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
