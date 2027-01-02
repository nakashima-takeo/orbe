import Foundation

extension HarnessHubRegistry {
  private struct PendingShutdown {
    let id: String
    let hub: HarnessHub
    let task: Task<Void, Never>
  }

  private struct PendingOrphanShutdown {
    let key: ObjectIdentifier
    let hub: HarnessHub
    let task: Task<Void, Never>
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    if entries.values.contains(where: { Self.entryHub($0).isKindInUse(kind) }) {
      return true
    }
    return orphanedStoppingHubs.values.contains { $0.hub.isKindInUse(kind) }
  }

  func waitForStoppingIfNeeded(conversationId: String) async throws {
    guard let canonicalId = HarnessConversationPersistence.canonicalUUIDString(conversationId)
    else { return }
    while case .stopping(let hub, let task) = entries[canonicalId] {
      try await HarnessTaskWait.value(of: task)
      try Task.checkCancellation()
      removeIfSameStopping(id: canonicalId, hub: hub)
    }
  }

  func isHeldByJob(conversationId: String) -> Bool {
    HarnessConversationPersistence.canonicalUUIDString(conversationId)
      .flatMap { entries[$0] }.map { Self.entryHub($0).owner == .job } ?? false
  }

  func jobHub(for conversationId: String) -> HarnessHub? {
    activeHub(for: conversationId).flatMap { $0.owner == .job ? $0 : nil }
  }

  func hasActiveOrWaitingWork(conversationId: String) -> Bool {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId),
      let entry = entries[canonical]
    else { return false }
    return Self.entryRequiresCloseConfirmation(entry)
  }

  var activeOrWaitingConversationCount: Int {
    entries.values.reduce(into: 0) { count, entry in
      if Self.entryRequiresCloseConfirmation(entry) { count += 1 }
    }
  }

  private static func entryRequiresCloseConfirmation(_ entry: Entry) -> Bool {
    guard entryHub(entry).owner != .job else { return false }
    return switch entry {
    case .starting(let hub):
      !hub.isClosing
    case .active(let hub):
      hub.hasActiveOrWaitingWork
    case .stopping:
      false
    }
  }

  @discardableResult
  func beginShutdown(
    conversationId: String,
    closure: HarnessConversationClosure? = nil,
    workspaceRootPath: String? = nil,
    matchingWorkspaceId: UUID? = nil
  ) -> Task<Void, Never>? {
    guard let canonicalId = HarnessConversationPersistence.canonicalUUIDString(conversationId)
    else {
      return nil
    }
    guard let entry = entries[canonicalId] else {
      if !isShuttingDown, let closure {
        _ = store?.markClosed(
          id: canonicalId,
          closure: closure,
          workspaceRootPath: workspaceRootPath,
          matchingWorkspaceId: matchingWorkspaceId,
          onlyIfOpen: true
        )
      }
      return nil
    }

    let hub: HarnessHub
    let task: Task<Void, Never>
    let transitionedToStopping: Bool
    switch entry {
    case .starting(let current), .active(let current):
      hub = current
      if closure != nil, !isShuttingDown {
        hub.emitSessionEndIfNeeded(reason: .closed)
      }
      hub.prepareShutdown(inquiryEnding: .closed)
      task = hub.startShutdownTask()
      entries[canonicalId] = .stopping(hub: hub, task: task)
      transitionedToStopping = true
    case .stopping(let current, let existingTask):
      hub = current
      task = existingTask
      transitionedToStopping = false
    }

    if !isShuttingDown {
      if transitionedToStopping {
        onConnectionsChanged?()
        emitQuotaModelHintsChangeIfNeeded()
      }
      applyClosureIfNeeded(
        id: canonicalId,
        hub: hub,
        closure: closure,
        workspaceRootPath: workspaceRootPath,
        matchingWorkspaceId: matchingWorkspaceId
      )
    }

    return Task { @MainActor [weak self] in
      await task.value
      self?.removeIfSameStopping(id: canonicalId, hub: hub)
    }
  }

  @discardableResult
  func beginShutdown(hub: HarnessHub) -> Task<Void, Never>? {
    if let canonicalId = HarnessConversationPersistence.canonicalUUIDString(hub.conversationId),
      let entry = entries[canonicalId],
      Self.entryHub(entry) === hub
    {
      return beginShutdown(conversationId: canonicalId)
    }
    if hub.isShutdownComplete {
      return nil
    }
    let task: Task<Void, Never>
    if let existing = hub.shutdownTask {
      task = existing
    } else {
      hub.prepareShutdown(inquiryEnding: .closed)
      task = hub.startShutdownTask()
    }
    return trackOrphanedStopping(hub, task: task)
  }

  private static func entryHub(_ entry: Entry) -> HarnessHub {
    switch entry {
    case .starting(let hub), .active(let hub), .stopping(let hub, _):
      hub
    }
  }

  func shutdown(
    conversationId: String,
    closure: HarnessConversationClosure? = nil,
    workspaceRootPath: String? = nil,
    matchingWorkspaceId: UUID? = nil
  ) async {
    if let waitTask = beginShutdown(
      conversationId: conversationId,
      closure: closure,
      workspaceRootPath: workspaceRootPath,
      matchingWorkspaceId: matchingWorkspaceId
    ) {
      await waitTask.value
    }
  }

  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    shutdownAllCount += 1
    var pending: [PendingShutdown] = []
    for (id, entry) in entries {
      switch entry {
      case .starting(let hub), .active(let hub):
        hub.prepareShutdown(inquiryEnding: .closed)
        let task = hub.startShutdownTask()
        entries[id] = .stopping(hub: hub, task: task)
        pending.append(PendingShutdown(id: id, hub: hub, task: task))
      case .stopping(let hub, let task):
        pending.append(PendingShutdown(id: id, hub: hub, task: task))
      }
    }
    onConnectionsChanged?()

    let orphaned = orphanedStoppingHubs.map {
      PendingOrphanShutdown(key: $0.key, hub: $0.value.hub, task: $0.value.task)
    }

    return Task { @MainActor [weak self] in
      defer { self?.shutdownAllCount -= 1 }
      await withTaskGroup(of: Void.self) { group in
        for item in pending {
          group.addTask { await item.task.value }
        }
        for item in orphaned {
          group.addTask { await item.task.value }
        }
      }
      for item in pending {
        self?.removeIfSameStopping(id: item.id, hub: item.hub)
      }
      for item in orphaned {
        self?.removeIfSameOrphaned(key: item.key, hub: item.hub)
      }
    }
  }

  func shutdownAll() async {
    await beginShutdownAll().value
  }

  func forceImmediateShutdownForExit() {
    markTerminating()
    for (id, entry) in entries {
      switch entry {
      case .starting(let hub), .active(let hub):
        hub.prepareShutdown(inquiryEnding: .closed)
        hub.signalImmediateStop()
        let task = hub.startShutdownTask()
        entries[id] = .stopping(hub: hub, task: task)
        Task { @MainActor [weak self] in
          await task.value
          self?.removeIfSameStopping(id: id, hub: hub)
        }
      case .stopping(let hub, _):
        hub.signalImmediateStop()
      }
    }
    onConnectionsChanged?()
    for entry in orphanedStoppingHubs.values {
      entry.hub.signalImmediateStop()
    }
  }
}
