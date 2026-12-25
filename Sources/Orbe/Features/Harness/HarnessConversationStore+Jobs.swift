import Foundation

extension HarnessConversationStore {
  struct JobConversation: Equatable {
    let id: UUID
    let createdAt: Date
  }

  func jobConversations() throws -> [JobConversation] {
    let database = try requireDatabase()
    do { return try database.jobConversations() } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func isJobConversation(_ id: UUID) -> Bool {
    (try? database?.isJobConversation(id)) ?? false
  }

  func deleteJobConversations(_ ids: [UUID]) throws {
    let database = try requireDatabase()
    do {
      try database.transaction { for id in ids { try database.deleteJobConversation(id) } }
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
