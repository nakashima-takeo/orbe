import Foundation

/// `BrowserStore` の外部ブラウザ自動転送ホスト操作（全プロファイル横断・ポート無しホスト完全一致）。
extension BrowserStore {
  func isExternalHandoffHost(_ host: String) -> Bool {
    let normalized = BrowserURLInput.normalizeDomain(host)
    guard !normalized.isEmpty else { return false }
    return externalHandoffHosts.contains(normalized)
  }

  /// 指定ホストの外部ブラウザ自動転送の有効／無効を 1 トランザクションで確定する。
  @discardableResult
  func setExternalHandoffHost(_ host: String, enabled: Bool, now: Date = Date())
    -> BrowserStoreCommitResult<Bool>
  {
    let normalized = BrowserURLInput.normalizeDomain(host)
    guard !normalized.isEmpty else { return .failed }
    let current = externalHandoffHosts.contains(normalized)
    guard current != enabled else { return noopResult(enabled) }
    return commit { db, draft in
      if enabled {
        try db?.upsertExternalHandoffHost(
          normalized, createdAt: BrowserPersistence.storedInstant(now))
        draft.externalHandoffHosts.insert(normalized)
      } else {
        try db?.deleteExternalHandoffHost(normalized)
        draft.externalHandoffHosts.remove(normalized)
      }
      return enabled
    }
  }
}
