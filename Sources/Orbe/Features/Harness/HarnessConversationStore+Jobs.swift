import Foundation

/// ジョブが作った会話。残すかどうかは、ジョブの履歴が決める。
extension HarnessConversationStore {
  struct JobConversation: Equatable {
    let id: UUID
    let createdAt: Date
  }

  func jobConversations() throws -> [JobConversation] {
    do { return try read { try $0.jobConversations() } } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  /// 保存されていない会話と、読めない会話は false。
  func isJobConversation(_ id: UUID) -> Bool {
    (try? read(id.uuidString) { try $0.isJobConversation(id) }) ?? false
  }

  /// 手動の会話の ID が混ざっていても、ジョブの会話だけを消す。
  func deleteJobConversations(_ ids: [UUID]) throws {
    do {
      let jobs = try read { database in try ids.filter { try database.isJobConversation($0) } }
      for id in jobs { unsavedChanges[id.uuidString] = nil }
      try save(jobs.map(\.uuidString)) { for id in jobs { try $0.deleteJobConversation(id) } }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }
}

extension HarnessConversationDatabase {
  fileprivate func jobConversations() throws -> [HarnessConversationStore.JobConversation] {
    try db.select(
      "SELECT id, created_at FROM conversations WHERE origin = ?",
      [.text(HarnessConversationOrigin.job.rawValue)]
    ) { row in
      guard let id = row.uuid(at: 0) else { throw Self.corrupt("invalid conversation id") }
      return .init(id: id, createdAt: row.date(at: 1))
    }
  }

  fileprivate func isJobConversation(_ id: UUID) throws -> Bool {
    try !db.select(
      "SELECT 1 FROM conversations WHERE id = ? AND origin = ?",
      [.uuid(id), .text(HarnessConversationOrigin.job.rawValue)]
    ) { _ in true }.isEmpty
  }

  fileprivate func deleteJobConversation(_ id: UUID) throws {
    try db.run(
      "DELETE FROM conversations WHERE id = ? AND origin = ?",
      [.uuid(id), .text(HarnessConversationOrigin.job.rawValue)])
  }
}
