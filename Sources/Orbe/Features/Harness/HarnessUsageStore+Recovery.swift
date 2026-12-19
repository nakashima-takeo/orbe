import Foundation

extension HarnessUsageStore {
  /// 回復待ちの再確認用に指定 CLI を取り直し、稼働中の接続から今回取得できた CLI を返す
  /// （未接続の `claude` はキャッシュの失効整理だけで、取得できたことにはしない）。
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
