import Foundation

extension HarnessUsageStore {
  func refreshForRecovery(
    kinds: [HarnessAgentKind],
    customAdapterCommands: [HarnessAgentKind: String?]
  ) async -> Set<HarnessAgentKind> {
    let startedAt = now()
    let liveKinds = kinds.filter { liveQuotaConnection($0) != nil }
    await refresh(kinds: kinds, force: true, customAdapterCommands: customAdapterCommands).value
    return Set(
      liveKinds.filter { kind in
        let quota = quota(for: kind)
        return quota.state == .loaded && (quota.updatedAt.map { $0 >= startedAt } ?? false)
      })
  }
}
