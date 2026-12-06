import Foundation
import Observation

/// workspace 単位の揮発 `LIVE` 投影ストア（DB 非永続・`@MainActor`）。
/// `BrowserLiveEndpointKey` ごとに workspace 固有の `id: UUID` を発行・再利用し、
/// 稼働優先の表示上限淘汰・ローカルスペースの選択状態・手動閉鎖済みポート集合を保持する。
@Observable
@MainActor
final class BrowserLiveStore {
  static let maxRunningPerWorkspace = 16
  static let maxStoppedPerWorkspace = 4
  static let maxTotalPerWorkspace = 16

  struct ProjectionResult: Equatable, Sendable {
    let removedEntryIds: [UUID]
    let autoOpenCandidate: BrowserLiveEntry?
  }

  private(set) var entriesByWorkspace: [UUID: [BrowserLiveEntry]] = [:]
  private(set) var activeLiveIdByWorkspace: [UUID: UUID] = [:]
  private(set) var manuallyClosedKeys: Set<BrowserLiveEndpointKey> = []
  private(set) var retainedRuntimeIds: Set<UUID> = []

  @ObservationIgnored private var entryIdsByKey: [BrowserLiveEndpointKey: UUID] = [:]
  @ObservationIgnored private var knownRootsByWorkspace: [UUID: Set<String>] = [:]

  init() {}

  func entries(for workspaceId: UUID) -> [BrowserLiveEntry] {
    entriesByWorkspace[workspaceId] ?? []
  }

  func runningCount(for workspaceId: UUID) -> Int {
    entries(for: workspaceId).reduce(into: 0) { count, entry in
      if entry.isRunning { count += 1 }
    }
  }

  func entry(id: UUID, in workspaceId: UUID) -> BrowserLiveEntry? {
    entriesByWorkspace[workspaceId]?.first { $0.id == id }
  }

  func entry(id: UUID) -> BrowserLiveEntry? {
    for entries in entriesByWorkspace.values {
      if let found = entries.first(where: { $0.id == id }) {
        return found
      }
    }
    return nil
  }

  func entryIds(for workspaceId: UUID) -> [UUID] {
    entries(for: workspaceId).map(\.id)
  }

  func activeLiveId(for workspaceId: UUID) -> UUID? {
    activeLiveIdByWorkspace[workspaceId]
  }

  func activeEntry(for workspaceId: UUID) -> BrowserLiveEntry? {
    guard let id = activeLiveIdByWorkspace[workspaceId] else { return nil }
    return entry(id: id, in: workspaceId)
  }

  func isManuallyClosed(_ key: BrowserLiveEndpointKey) -> Bool {
    manuallyClosedKeys.contains(key)
  }

  func hasRetainedRuntime(_ entryId: UUID) -> Bool {
    retainedRuntimeIds.contains(entryId)
  }

  /// セッションが保持中の `LIVE` ランタイム ID 集合を同期する（サイドバーの停止カード開閉判定用）。
  func updateRetainedRuntimeIds(_ runtimeIds: Set<UUID>) {
    var existingIds: Set<UUID> = []
    for entries in entriesByWorkspace.values {
      for entry in entries {
        existingIds.insert(entry.id)
      }
    }
    let next = existingIds.intersection(runtimeIds)
    if next != retainedRuntimeIds {
      retainedRuntimeIds = next
    }
  }

  @discardableResult
  func selectLive(_ entryId: UUID, in workspaceId: UUID) -> BrowserLiveEntry? {
    guard let target = entry(id: entryId, in: workspaceId) else { return nil }
    if activeLiveIdByWorkspace[workspaceId] != entryId {
      activeLiveIdByWorkspace[workspaceId] = entryId
    }
    return target
  }

  func clearActiveLive(in workspaceId: UUID) {
    if activeLiveIdByWorkspace[workspaceId] != nil {
      activeLiveIdByWorkspace.removeValue(forKey: workspaceId)
    }
  }

  func markManuallyClosed(_ key: BrowserLiveEndpointKey) {
    manuallyClosedKeys.insert(key)
  }

  /// 稼働中 `LIVE` の閉鎖: 手動閉鎖集合へ登録して選択を解除し、一覧には残す。
  @discardableResult
  func closeRunningEntry(_ entryId: UUID, in workspaceId: UUID) -> BrowserLiveEntry? {
    guard let target = entry(id: entryId, in: workspaceId), target.isRunning else { return nil }
    manuallyClosedKeys.insert(target.endpointKey)
    if activeLiveIdByWorkspace[workspaceId] == entryId {
      activeLiveIdByWorkspace.removeValue(forKey: workspaceId)
    }
    return target
  }

  /// 停止済み `LIVE` の削除: 一覧から除去して選択を解除する。手動閉鎖集合は変更しない。
  @discardableResult
  func removeStoppedEntry(_ entryId: UUID, in workspaceId: UUID) -> BrowserLiveEntry? {
    guard var list = entriesByWorkspace[workspaceId],
      let index = list.firstIndex(where: { $0.id == entryId }),
      !list[index].isRunning
    else { return nil }
    let removed = list.remove(at: index)
    if list.isEmpty {
      entriesByWorkspace.removeValue(forKey: workspaceId)
    } else {
      entriesByWorkspace[workspaceId] = list
    }
    if activeLiveIdByWorkspace[workspaceId] == entryId {
      activeLiveIdByWorkspace.removeValue(forKey: workspaceId)
    }
    retainedRuntimeIds.remove(entryId)
    return removed
  }

  /// workspace 削除時の全状態破棄。消滅した全 `entry.id` を返す。
  @discardableResult
  func removeWorkspace(_ workspaceId: UUID) -> [UUID] {
    let removedIds = entryIds(for: workspaceId)
    entriesByWorkspace.removeValue(forKey: workspaceId)
    activeLiveIdByWorkspace.removeValue(forKey: workspaceId)
    retainedRuntimeIds.subtract(removedIds)
    purgeWorkspaceKeyMetadata(workspaceId)
    return removedIds
  }

  /// OS 観測スナップショットを各 workspace へ投影し、消滅 ID と初回自動オープン候補を返す。
  @discardableResult
  func project(
    snapshot: BrowserLiveObservedSnapshot,
    targets: [BrowserLiveWorkspaceTarget],
    now: Date,
    activeWorkspaceId: UUID?,
    retainedRuntimeIds: Set<UUID> = []
  ) -> ProjectionResult {
    let previousOrderedIds = entriesByWorkspace.keys
      .sorted { $0.uuidString < $1.uuidString }
      .flatMap { entriesByWorkspace[$0, default: []].map(\.id) }

    var rootsByWorkspace: [UUID: Set<String>] = [:]
    for target in targets {
      rootsByWorkspace[target.workspaceId, default: []].formUnion(target.roots)
    }

    var nextEntriesByWorkspace: [UUID: [BrowserLiveEntry]] = [:]
    var nextActiveByWorkspace: [UUID: UUID] = [:]
    var nextIdSet: Set<UUID> = []
    var autoOpenCandidate: BrowserLiveEntry?

    let context = ProjectionContext(
      snapshot: snapshot,
      now: now,
      activeWorkspaceId: activeWorkspaceId,
      retainedRuntimeIds: retainedRuntimeIds)

    for (workspaceId, roots) in rootsByWorkspace {
      let projection = projectWorkspace(
        workspaceId: workspaceId, roots: roots, context: context)
      if !projection.entries.isEmpty {
        nextEntriesByWorkspace[workspaceId] = projection.entries
        for entry in projection.entries {
          nextIdSet.insert(entry.id)
        }
      }
      if let activeId = projection.activeLiveId {
        nextActiveByWorkspace[workspaceId] = activeId
      }
      if let candidate = projection.autoOpenCandidate {
        autoOpenCandidate = candidate
      }
    }

    // 監視対象 workspace・worktreeRoot の外へ出たメタデータ（UUID 割当・手動閉鎖記憶）を自動回収する。
    entryIdsByKey = entryIdsByKey.filter { key, _ in
      rootsByWorkspace[key.workspaceId]?.contains(key.worktreeRoot) == true
    }
    let retainedClosedKeys = manuallyClosedKeys.filter { key in
      rootsByWorkspace[key.workspaceId]?.contains(key.worktreeRoot) == true
    }
    if retainedClosedKeys != manuallyClosedKeys {
      manuallyClosedKeys = retainedClosedKeys
    }
    knownRootsByWorkspace = rootsByWorkspace

    if entriesByWorkspace != nextEntriesByWorkspace {
      entriesByWorkspace = nextEntriesByWorkspace
    }
    if activeLiveIdByWorkspace != nextActiveByWorkspace {
      activeLiveIdByWorkspace = nextActiveByWorkspace
    }
    let nextRetained = nextIdSet.intersection(retainedRuntimeIds)
    if nextRetained != self.retainedRuntimeIds {
      self.retainedRuntimeIds = nextRetained
    }

    let removedIds = previousOrderedIds.filter { !nextIdSet.contains($0) }
    return ProjectionResult(
      removedEntryIds: removedIds,
      autoOpenCandidate: autoOpenCandidate)
  }

  private struct ProjectionContext {
    let snapshot: BrowserLiveObservedSnapshot
    let now: Date
    let activeWorkspaceId: UUID?
    let retainedRuntimeIds: Set<UUID>
  }

  private struct WorkspaceProjection {
    let entries: [BrowserLiveEntry]
    let activeLiveId: UUID?
    let autoOpenCandidate: BrowserLiveEntry?
  }

  private func projectWorkspace(
    workspaceId: UUID,
    roots: Set<String>,
    context: ProjectionContext
  ) -> WorkspaceProjection {
    let previousEntries = entriesByWorkspace[workspaceId] ?? []
    let previousByKey = Dictionary(
      uniqueKeysWithValues: previousEntries.map { ($0.endpointKey, $0) })
    let matchedRunningByKey = matchRunningServers(
      workspaceId: workspaceId, roots: roots, snapshot: context.snapshot)

    let adoptedRunning = Array(
      matchedRunningByKey
        .map { key, server in
          BrowserLiveEntry(
            id: resolveEntryId(for: key),
            workspaceId: workspaceId,
            worktreeRoot: server.worktreeRoot,
            displayHost: server.displayHost,
            port: server.port,
            url: server.url,
            state: .running)
        }
        .sorted {
          ($0.port, $0.worktreeRoot, $0.displayHost) < ($1.port, $1.worktreeRoot, $1.displayHost)
        }
        .prefix(Self.maxRunningPerWorkspace))

    let activeId = activeLiveIdByWorkspace[workspaceId]
    let stoppedLimit = min(
      Self.maxStoppedPerWorkspace, max(0, Self.maxTotalPerWorkspace - adoptedRunning.count))
    let adoptedStopped = selectStoppedEntries(
      previousEntries: previousEntries,
      excludedKeys: Set(matchedRunningByKey.keys),
      roots: roots,
      context: StoppedSelectionContext(
        now: context.now, activeId: activeId,
        retainedRuntimeIds: context.retainedRuntimeIds, limit: stoppedLimit))

    let finalEntries = adoptedRunning + adoptedStopped
    let nextActiveId = activeId.flatMap { id in
      finalEntries.contains(where: { $0.id == id }) ? id : nil
    }
    let previousKnownRoots = knownRootsByWorkspace[workspaceId] ?? []
    let candidate =
      workspaceId == context.activeWorkspaceId
      ? firstAutoOpenCandidate(
        adoptedRunning: adoptedRunning, previousByKey: previousByKey,
        matchedRunningByKey: matchedRunningByKey, previousKnownRoots: previousKnownRoots)
      : nil
    return WorkspaceProjection(
      entries: finalEntries, activeLiveId: nextActiveId, autoOpenCandidate: candidate)
  }

  private func resolveEntryId(for key: BrowserLiveEndpointKey) -> UUID {
    if let existing = entryIdsByKey[key] {
      return existing
    }
    let created = UUID()
    entryIdsByKey[key] = created
    return created
  }

  private func purgeWorkspaceKeyMetadata(_ workspaceId: UUID) {
    entryIdsByKey = entryIdsByKey.filter { $0.key.workspaceId != workspaceId }
    knownRootsByWorkspace.removeValue(forKey: workspaceId)
    let filtered = manuallyClosedKeys.filter { $0.workspaceId != workspaceId }
    if filtered != manuallyClosedKeys {
      manuallyClosedKeys = filtered
    }
  }
}

extension BrowserLiveStore {
  private struct StoppedSelectionContext {
    let now: Date
    let activeId: UUID?
    let retainedRuntimeIds: Set<UUID>
    let limit: Int
  }

  private func matchRunningServers(
    workspaceId: UUID,
    roots: Set<String>,
    snapshot: BrowserLiveObservedSnapshot
  ) -> [BrowserLiveEndpointKey: BrowserLiveObservedServer] {
    var matched: [BrowserLiveEndpointKey: BrowserLiveObservedServer] = [:]
    for server in snapshot.running where roots.contains(server.worktreeRoot) {
      let key = BrowserLiveEndpointKey(
        workspaceId: workspaceId,
        worktreeRoot: server.worktreeRoot,
        baseHost: server.baseHost,
        port: server.port)
      matched[key] = server
    }
    return matched
  }

  private func firstAutoOpenCandidate(
    adoptedRunning: [BrowserLiveEntry],
    previousByKey: [BrowserLiveEndpointKey: BrowserLiveEntry],
    matchedRunningByKey: [BrowserLiveEndpointKey: BrowserLiveObservedServer],
    previousKnownRoots: Set<String>
  ) -> BrowserLiveEntry? {
    adoptedRunning.first { entry in
      let key = entry.endpointKey
      guard previousKnownRoots.contains(entry.worktreeRoot),
        previousByKey[key]?.isRunning != true,
        let server = matchedRunningByKey[key],
        !server.isBaseline,
        !manuallyClosedKeys.contains(key)
      else { return false }
      return true
    }
  }

  private func selectStoppedEntries(
    previousEntries: [BrowserLiveEntry],
    excludedKeys: Set<BrowserLiveEndpointKey>,
    roots: Set<String>,
    context: StoppedSelectionContext
  ) -> [BrowserLiveEntry] {
    guard context.limit > 0 else { return [] }
    var stoppedCandidates: [BrowserLiveEntry] = []
    for previous in previousEntries {
      guard !excludedKeys.contains(previous.endpointKey),
        roots.contains(previous.worktreeRoot)
      else { continue }
      var stopped = previous
      if stopped.isRunning {
        stopped.state = .stopped(stoppedAt: context.now)
      }
      stoppedCandidates.append(stopped)
    }

    let prioritized = stoppedCandidates.sorted { lhs, rhs in
      let lhsActive = lhs.id == context.activeId
      let rhsActive = rhs.id == context.activeId
      if lhsActive != rhsActive { return lhsActive }
      let lhsRetained = context.retainedRuntimeIds.contains(lhs.id)
      let rhsRetained = context.retainedRuntimeIds.contains(rhs.id)
      if lhsRetained != rhsRetained { return lhsRetained }
      let lhsDate = lhs.stoppedAt ?? .distantPast
      let rhsDate = rhs.stoppedAt ?? .distantPast
      if lhsDate != rhsDate { return lhsDate > rhsDate }
      return (lhs.port, lhs.worktreeRoot, lhs.displayHost)
        < (rhs.port, rhs.worktreeRoot, rhs.displayHost)
    }

    return prioritized.prefix(context.limit).sorted { lhs, rhs in
      let lhsDate = lhs.stoppedAt ?? .distantPast
      let rhsDate = rhs.stoppedAt ?? .distantPast
      if lhsDate != rhsDate { return lhsDate > rhsDate }
      return (lhs.port, lhs.worktreeRoot, lhs.displayHost)
        < (rhs.port, rhs.worktreeRoot, rhs.displayHost)
    }
  }
}
