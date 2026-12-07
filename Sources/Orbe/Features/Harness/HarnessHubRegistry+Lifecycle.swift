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

  @MainActor
  private final class StoppingWaiter {
    private var continuation: CheckedContinuation<Void, Error>?

    func attach(_ continuation: CheckedContinuation<Void, Error>) {
      self.continuation = continuation
    }

    func resume(_ result: Result<Void, Error>) {
      guard let continuation else { return }
      self.continuation = nil
      continuation.resume(with: result)
    }
  }

  func isKindInUse(_ kind: HarnessAgentKind) -> Bool {
    if entries.values.contains(where: { Self.entryHub($0).isKindInUse(kind) }) {
      return true
    }
    return orphanedStoppingHubs.values.contains { $0.hub.isKindInUse(kind) }
  }

  /// 対象会話が `.stopping` のあいだ回収完了を待機する（停止タスク自体はキャンセルしない）。
  func waitForStoppingIfNeeded(conversationId: String) async throws {
    guard let canonicalId = HarnessConversationPersistence.canonicalUUIDString(conversationId)
    else { return }
    while case .stopping(let hub, let task) = entries[canonicalId] {
      try await Self.awaitTaskRespectingCancellation(task)
      try Task.checkCancellation()
      removeIfSameStopping(id: canonicalId, hub: hub)
    }
  }

  private static func awaitTaskRespectingCancellation(_ task: Task<Void, Never>) async throws {
    try Task.checkCancellation()
    let waiter = StoppingWaiter()
    try await withTaskCancellationHandler {
      let _: Void = try await withCheckedThrowingContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
          return
        }
        waiter.attach(continuation)
        Task { @MainActor in
          await task.value
          waiter.resume(.success(()))
        }
      }
    } onCancel: {
      Task { @MainActor in
        waiter.resume(.failure(CancellationError()))
      }
    }
  }

  func isStarting(conversationId: String) -> Bool {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId)
    else { return false }
    if case .starting(let hub) = entries[canonical] {
      return !hub.isClosing
    }
    return false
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
    switch entry {
    case .starting(let hub):
      !hub.isClosing
    case .active(let hub):
      hub.hasActiveOrWaitingWork
    case .stopping:
      false
    }
  }

  /// 同一 `@MainActor` ターンで `prepareShutdown()`・`.stopping` 遷移・閉鎖記録まで完了させ、回収待ちタスクを返す。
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
    switch entry {
    case .starting(let current), .active(let current):
      hub = current
      hub.prepareShutdown()
      task = hub.startShutdownTask()
      entries[canonicalId] = .stopping(hub: hub, task: task)
    case .stopping(let current, let existingTask):
      hub = current
      task = existingTask
    }

    if !isShuttingDown {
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

  /// 参照同一性（`===`）が現在エントリと一致するときのみレジストリ経由で停止し、
  /// 不一致・未登録の孤立ハブは他ハブを巻き込まず回収完了まで追跡する。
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
      hub.prepareShutdown()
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

  /// 同一 `@MainActor` ターンで全 `.starting`/`.active` を同期整理して `.stopping` へ移し、並列回収タスクを返す（閉鎖マーク無し）。
  @discardableResult
  func beginShutdownAll() -> Task<Void, Never> {
    shutdownAllCount += 1
    var pending: [PendingShutdown] = []
    for (id, entry) in entries {
      switch entry {
      case .starting(let hub), .active(let hub):
        hub.prepareShutdown()
        let task = hub.startShutdownTask()
        entries[id] = .stopping(hub: hub, task: task)
        pending.append(PendingShutdown(id: id, hub: hub, task: task))
      case .stopping(let hub, let task):
        pending.append(PendingShutdown(id: id, hub: hub, task: task))
      }
    }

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

  /// 全 `.starting`/`.active` へ先に同期 `prepareShutdown()` を実行してから全件のプロセス停止を並列待機する。
  func shutdownAll() async {
    await beginShutdownAll().value
  }

  /// `.terminateLater` を経ない終了経路および `deinit` 向けの同期 `SIGTERM`＋回収開始安全網。
  func forceImmediateShutdownForExit() {
    markTerminating()
    for (id, entry) in entries {
      switch entry {
      case .starting(let hub), .active(let hub):
        hub.prepareShutdown()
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
    for entry in orphanedStoppingHubs.values {
      entry.hub.signalImmediateStop()
    }
  }
}
