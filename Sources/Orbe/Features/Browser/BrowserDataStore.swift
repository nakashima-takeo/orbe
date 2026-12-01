import Foundation
import WebKit

/// プロファイル別 `WKWebsiteDataStore` の唯一の生成・削除口。
/// 動的隔離判定（`StateDir.isIsolated || !store.available`）が真の間は
/// `.default()`・`WKWebsiteDataStore(forIdentifier:)`・`remove(forIdentifier:)` を一切評価せず、
/// プロファイル UUID ごとに独立した `.nonPersistent()` をキャッシュ共有する。
@MainActor
final class BrowserDataStoreRegistry {
  typealias PersistentStoreRemover = @MainActor (UUID, @escaping (Bool) -> Void) -> Void

  private let isIsolatedProvider: () -> Bool
  private var nonPersistentStores: [UUID: WKWebsiteDataStore] = [:]
  private let remover: PersistentStoreRemover

  var isIsolated: Bool { isIsolatedProvider() }

  init(
    isIsolated: @escaping () -> Bool = { StateDir.isIsolated },
    remover: @escaping PersistentStoreRemover = BrowserDataStoreRegistry.defaultRemover
  ) {
    isIsolatedProvider = isIsolated
    self.remover = remover
  }

  func store(for profileId: UUID) -> WKWebsiteDataStore {
    if isIsolated {
      if let existing = nonPersistentStores[profileId] {
        return existing
      }
      let created = WKWebsiteDataStore.nonPersistent()
      nonPersistentStores[profileId] = created
      return created
    }
    return WKWebsiteDataStore(forIdentifier: profileId)
  }

  func releaseCache(for profileId: UUID) {
    nonPersistentStores.removeValue(forKey: profileId)
  }

  func removePersistentStore(for profileId: UUID, completion: @escaping (Bool) -> Void) {
    guard !isIsolated else {
      completion(false)
      return
    }
    remover(profileId, completion)
  }

  /// 指定プロファイルの `WKWebsiteDataStore` のみを対象に、対象ホストへ一致する非 Cookie のサイトデータレコードと
  /// `httpCookieStore` の該当 Cookie を並列削除し、両完了後にメインスレッドで通知する。
  func clearSiteData(
    for profileId: UUID, targetHost: String, completion: @escaping @MainActor (Bool) -> Void
  ) {
    let normalized = BrowserSiteDataMatcher.normalizeDomain(targetHost)
    guard !normalized.isEmpty else {
      completion(false)
      return
    }
    let dataStore = store(for: profileId)
    var recordTypes = WKWebsiteDataStore.allWebsiteDataTypes()
    recordTypes.remove(WKWebsiteDataTypeCookies)
    let group = DispatchGroup()

    group.enter()
    dataStore.fetchDataRecords(ofTypes: recordTypes) { records in
      let matched = records.filter {
        BrowserSiteDataMatcher.matchesRecordDisplayName($0.displayName, targetHost: normalized)
      }
      if matched.isEmpty {
        group.leave()
      } else {
        dataStore.removeData(ofTypes: recordTypes, for: matched) {
          group.leave()
        }
      }
    }

    group.enter()
    let cookieStore = dataStore.httpCookieStore
    cookieStore.getAllCookies { cookies in
      let matched = cookies.filter {
        BrowserSiteDataMatcher.matchesCookieDomain($0.domain, targetHost: normalized)
      }
      if matched.isEmpty {
        group.leave()
        return
      }
      let cookieGroup = DispatchGroup()
      for cookie in matched {
        cookieGroup.enter()
        cookieStore.delete(cookie) {
          cookieGroup.leave()
        }
      }
      cookieGroup.notify(queue: .main) {
        group.leave()
      }
    }

    group.notify(queue: .main) {
      MainActor.assumeIsolated {
        completion(true)
      }
    }
  }

  static func defaultRemover(_ profileId: UUID, completion: @escaping (Bool) -> Void) {
    // WebKit 未初期化状態での `remove(forIdentifier:)` は `WebKit::InitializeWebKit2()` 未実行により
    // 完了ディスパッチで SIGSEGV する。削除実行時のみ軽量に WebKit2 を初期化する。
    _ = WKWebViewConfiguration()
    WKWebsiteDataStore.remove(forIdentifier: profileId) { error in
      DispatchQueue.main.async {
        if let error {
          NSLog("[browser] failed to remove WKWebsiteDataStore \(profileId): \(error)")
          completion(false)
        } else {
          completion(true)
        }
      }
    }
  }
}
