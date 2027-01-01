import Foundation
import os

extension HarnessConversationStore {
  typealias ConversationChange = @MainActor (HarnessConversationDatabase) throws -> Void

  struct UnsavedChanges {
    var contents: [ConversationChange] = []
    var closures: [ConversationChange] = []

    @MainActor
    fileprivate func write(into database: HarnessConversationDatabase) throws {
      for change in contents + closures { try change(database) }
    }
  }

  static let saveRetryInterval: TimeInterval = 10

  func save<T>(
    _ ids: [String], _ change: (HarnessConversationDatabase) throws -> T
  ) throws -> T {
    let database = try requireDatabase()
    do {
      let result = try database.transaction {
        for id in ids { try unsavedChanges[id]?.write(into: database) }
        return try change(database)
      }
      for id in ids { unsavedChanges[id] = nil }
      return result
    } catch {
      faultIfBroken(error)
      throw error
    }
  }

  func hold(_ id: String, _ add: (inout UnsavedChanges) -> Void) -> Bool {
    guard let database else { return false }
    var changes = unsavedChanges[id] ?? UnsavedChanges()
    add(&changes)
    do {
      try database.withoutSaving { try changes.write(into: database) }
    } catch {
      Log.harness.error(
        """
        changes to conversation \(id, privacy: .public) are lost: \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      faultIfBroken(error)
      return false
    }
    unsavedChanges[id] = changes
    scheduleSaveRetry()
    return true
  }

  func saveUnsaved() {
    for id in unsavedChanges.keys { try? save([id]) { _ in } }
  }

  private func scheduleSaveRetry() {
    guard cancelSaveRetry == nil, !unsavedChanges.isEmpty else { return }
    let retryAt = clock.now() + Self.saveRetryInterval
    cancelSaveRetry = clock.schedule(retryAt, .main) { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.cancelSaveRetry = nil
        self.saveUnsaved()
        self.scheduleSaveRetry()
      }
    }
  }

  func read<T>(
    _ id: String? = nil, _ query: (HarnessConversationDatabase) throws -> T
  ) throws -> T {
    let database = try requireDatabase()
    let unsaved = unsavedChanges.filter { id == nil || $0.key == id }.values
    guard !unsaved.isEmpty else { return try query(database) }
    return try database.withoutSaving {
      for changes in unsaved { try changes.write(into: database) }
      return try query(database)
    }
  }
}
