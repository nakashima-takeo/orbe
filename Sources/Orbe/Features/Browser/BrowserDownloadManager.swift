import Foundation
import Observation
import WebKit

/// セッション単位の `WKDownload` 管理とプロファイル削除連動の解放窓口。
@Observable @MainActor
final class BrowserDownloadManager: NSObject {
  nonisolated static let maxConcurrentDownloads = 8
  nonisolated static let burstWindowSeconds: TimeInterval = 5
  nonisolated static let maxDownloadsPerBurstWindow = 10
  nonisolated static let maxHistoryItems = 100

  /// テスト隔離用の保存先上書き。`TestIsolation.beginCase()` が毎テスト `caseDir/downloads` へ張り直す。
  nonisolated(unsafe) static var directoryOverride: URL?

  private(set) var items: [BrowserDownloadItem] = []

  var activeDownloads: [BrowserDownloadItem] {
    items.filter { $0.state.isInProgress }
  }

  var hasFinishedItems: Bool {
    items.contains { !$0.state.isInProgress }
  }

  func items(for profileId: UUID?) -> [BrowserDownloadItem] {
    guard let profileId else { return [] }
    return items.filter { $0.profileId == profileId }
  }

  func activeDownloads(for profileId: UUID?) -> [BrowserDownloadItem] {
    guard let profileId else { return [] }
    return items.filter { $0.profileId == profileId && $0.state.isInProgress }
  }

  func hasFinishedItems(for profileId: UUID?) -> Bool {
    guard let profileId else { return false }
    return items.contains { $0.profileId == profileId && !$0.state.isInProgress }
  }

  @ObservationIgnored var onDownloadStarted: ((BrowserDownloadItem) -> Void)?
  @ObservationIgnored var onDownloadCompleted: ((BrowserDownloadItem) -> Void)?
  @ObservationIgnored var onDownloadFailed: ((BrowserDownloadItem) -> Void)?

  @ObservationIgnored private var recordsByDownload: [ObjectIdentifier: ActiveRecord] = [:]
  @ObservationIgnored private var downloadsByItemId: [UUID: WKDownload] = [:]
  @ObservationIgnored private var recentStartTimestamps: [Date] = []
  @ObservationIgnored private let maxHistoryItems: Int
  @ObservationIgnored private let now: () -> Date

  private final class ActiveRecord {
    let itemId: UUID
    let profileId: UUID
    let shouldAllowRedirect: ((URL) -> Bool)?
    var observations: [NSKeyValueObservation] = []

    init(itemId: UUID, profileId: UUID, shouldAllowRedirect: ((URL) -> Bool)? = nil) {
      self.itemId = itemId
      self.profileId = profileId
      self.shouldAllowRedirect = shouldAllowRedirect
    }

    func invalidateObservations() {
      for obs in observations { obs.invalidate() }
      observations.removeAll()
    }
  }

  init(
    maxHistoryItems: Int = BrowserDownloadManager.maxHistoryItems,
    now: @escaping () -> Date = Date.init
  ) {
    self.maxHistoryItems = max(1, maxHistoryItems)
    self.now = now
    super.init()
  }

  /// 進行中項目の予約済み保存先集合を返す（完了・失敗・キャンセル済みおよび自項目は含めない）。
  static func reservedDestinationURLs(
    in items: [BrowserDownloadItem], excludingItemId: UUID? = nil
  ) -> Set<URL> {
    Set(
      items.compactMap { item -> URL? in
        guard item.state.isInProgress, item.id != excludingItemId else { return nil }
        return item.destinationURL
      })
  }

  /// 履歴件数が上限を超える間、進行中項目を保護しつつ最古の完了系項目から順に破棄する。
  static func trimHistory(_ items: inout [BrowserDownloadItem], maxItems: Int) {
    while items.count > maxItems,
      let oldestFinished = items.lastIndex(where: { !$0.state.isInProgress })
    {
      items.remove(at: oldestFinished)
    }
  }

  static func resolvedDirectory() -> URL {
    if let override = directoryOverride {
      return override
    }
    if StateDir.isIsolated, let base = StateDir.base() {
      return base.appendingPathComponent("downloads", isDirectory: true)
    }
    return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Downloads", isDirectory: true)
  }

  func attach(
    _ download: WKDownload,
    profileId: UUID,
    suggestedName: String? = nil,
    shouldAllowRedirect: ((URL) -> Bool)? = nil
  ) {
    let timestamp = now()
    recentStartTimestamps.removeAll { prior in
      let elapsed = timestamp.timeIntervalSince(prior)
      return elapsed >= Self.burstWindowSeconds || elapsed < 0
    }
    guard recordsByDownload.count < Self.maxConcurrentDownloads,
      recentStartTimestamps.count < Self.maxDownloadsPerBurstWindow
    else {
      download.delegate = nil
      download.cancel(nil)
      return
    }
    recentStartTimestamps.append(timestamp)

    let itemId = UUID()
    let initialName = BrowserDownloadPath.sanitizeFilename(
      suggestedName ?? BrowserDownloadPath.fallbackFilename(for: download.originalRequest?.url))
    let item = BrowserDownloadItem(
      id: itemId, profileId: profileId, filename: initialName, destinationURL: nil,
      receivedBytes: 0, expectedBytes: -1, state: .inProgress)
    let record = ActiveRecord(
      itemId: itemId, profileId: profileId, shouldAllowRedirect: shouldAllowRedirect)
    let progress = download.progress
    record.observations = [
      progress.observe(\.completedUnitCount, options: [.new]) { [weak self] prog, _ in
        let completed = prog.completedUnitCount
        let total = prog.totalUnitCount
        DispatchQueue.main.async {
          self?.updateProgress(itemId: itemId, received: completed, expected: total)
        }
      },
      progress.observe(\.totalUnitCount, options: [.new]) { [weak self] prog, _ in
        let completed = prog.completedUnitCount
        let total = prog.totalUnitCount
        DispatchQueue.main.async {
          self?.updateProgress(itemId: itemId, received: completed, expected: total)
        }
      },
    ]
    recordsByDownload[ObjectIdentifier(download)] = record
    downloadsByItemId[itemId] = download
    items.insert(item, at: 0)
    trimHistoryIfNeeded()
    download.delegate = self
  }

  func cancel(_ itemId: UUID) {
    if let download = downloadsByItemId.removeValue(forKey: itemId) {
      if let record = recordsByDownload.removeValue(forKey: ObjectIdentifier(download)) {
        record.invalidateObservations()
      }
      download.delegate = nil
      download.cancel(nil)
    }
    updateItem(itemId) { item in
      guard item.state.isInProgress else { return }
      item.state = .cancelled
    }
  }

  /// プロファイル削除時に該当プロファイルの進行中 `WKDownload` を即時キャンセル・解放し、
  /// 一覧・進捗カードからも対象プロファイルの項目をすべて除去する。
  func cancelAndPurge(profileId: UUID) {
    let targetIds = items.filter { $0.profileId == profileId }.map(\.id)
    for itemId in targetIds {
      if let download = downloadsByItemId.removeValue(forKey: itemId) {
        if let record = recordsByDownload.removeValue(forKey: ObjectIdentifier(download)) {
          record.invalidateObservations()
        }
        download.delegate = nil
        download.cancel(nil)
      }
    }
    let remainingRecords = recordsByDownload.filter { $0.value.profileId == profileId }
    for (key, record) in remainingRecords {
      record.invalidateObservations()
      recordsByDownload.removeValue(forKey: key)
    }
    items.removeAll { $0.profileId == profileId }
  }

  func cancelAll() {
    let downloads = Array(downloadsByItemId.values)
    downloadsByItemId.removeAll()
    for record in recordsByDownload.values {
      record.invalidateObservations()
    }
    recordsByDownload.removeAll()
    for download in downloads {
      download.delegate = nil
      download.cancel(nil)
    }
    for index in items.indices where items[index].state.isInProgress {
      items[index].state = .cancelled
    }
  }

  func clearCompleted() {
    items.removeAll { !$0.state.isInProgress }
  }

  func clearCompleted(for profileId: UUID) {
    items.removeAll { $0.profileId == profileId && !$0.state.isInProgress }
  }

  // MARK: - 内部補助

  private func cancelByPolicy(_ download: WKDownload) {
    guard let record = detach(download) else { return }
    updateItem(record.itemId) { item in
      guard item.state.isInProgress else { return }
      item.state = .cancelled
    }
  }

  private func fail(_ download: WKDownload, error: Error) {
    guard let record = detach(download) else { return }
    var failedItem: BrowserDownloadItem?
    updateItem(record.itemId) { item in
      item.state = .failed(error.localizedDescription)
      failedItem = item
    }
    if let failedItem {
      onDownloadFailed?(failedItem)
    }
  }

  private func detach(_ download: WKDownload) -> ActiveRecord? {
    download.delegate = nil
    guard let record = recordsByDownload.removeValue(forKey: ObjectIdentifier(download)) else {
      return nil
    }
    record.invalidateObservations()
    downloadsByItemId.removeValue(forKey: record.itemId)
    return record
  }

  private func trimHistoryIfNeeded() {
    Self.trimHistory(&items, maxItems: maxHistoryItems)
  }

  private func updateProgress(itemId: UUID, received: Int64, expected: Int64) {
    guard downloadsByItemId[itemId] != nil else { return }
    updateItem(itemId) { item in
      guard item.state.isInProgress else { return }
      item.receivedBytes = max(item.receivedBytes, received)
      if expected > 0 {
        item.expectedBytes = expected
      }
    }
  }

  private func updateItem(_ id: UUID, _ mutate: (inout BrowserDownloadItem) -> Void) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    var copy = items[index]
    mutate(&copy)
    items[index] = copy
  }
}

// MARK: - WKDownloadDelegate

extension BrowserDownloadManager: WKDownloadDelegate {
  func download(
    _ download: WKDownload,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    decisionHandler: @escaping @MainActor (WKDownload.RedirectPolicy) -> Void
  ) {
    guard let record = recordsByDownload[ObjectIdentifier(download)] else {
      decisionHandler(.cancel)
      return
    }
    guard let url = request.url,
      BrowserURLInput.isValidHTTPNavigationURL(url),
      record.shouldAllowRedirect?(url) ?? true
    else {
      cancelByPolicy(download)
      decisionHandler(.cancel)
      download.cancel(nil)
      return
    }
    decisionHandler(.allow)
  }

  func download(
    _ download: WKDownload,
    decideDestinationUsing response: URLResponse,
    suggestedFilename: String,
    completionHandler: @escaping @MainActor (URL?) -> Void
  ) {
    guard let record = recordsByDownload[ObjectIdentifier(download)] else {
      completionHandler(nil)
      return
    }
    let responseScheme = response.url?.scheme?.lowercased()
    guard let responseScheme, BrowserTabRuntime.allowedDownloadSchemes.contains(responseScheme)
    else {
      cancelByPolicy(download)
      completionHandler(nil)
      download.cancel(nil)
      return
    }
    if responseScheme == "http" || responseScheme == "https" {
      guard let url = response.url, BrowserURLInput.isValidHTTPNavigationURL(url) else {
        cancelByPolicy(download)
        completionHandler(nil)
        download.cancel(nil)
        return
      }
    }
    let directory = Self.resolvedDirectory()
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      fail(download, error: error)
      completionHandler(nil)
      return
    }
    let reservedURLs = Self.reservedDestinationURLs(in: items, excludingItemId: record.itemId)
    let destination = BrowserDownloadPath.uniqueDestinationURL(
      in: directory, filename: suggestedFilename, excluding: reservedURLs)
    let expected = response.expectedContentLength
    var startedItem: BrowserDownloadItem?
    updateItem(record.itemId) { item in
      item.filename = destination.lastPathComponent
      item.destinationURL = destination
      if expected > 0 {
        item.expectedBytes = expected
      }
      startedItem = item
    }
    completionHandler(destination)
    if let startedItem {
      onDownloadStarted?(startedItem)
    }
  }

  func downloadDidFinish(_ download: WKDownload) {
    let progressCompleted = download.progress.completedUnitCount
    guard let record = detach(download) else { return }
    var finishedItem: BrowserDownloadItem?
    updateItem(record.itemId) { item in
      var finalReceived = max(item.receivedBytes, progressCompleted)
      if let destination = item.destinationURL,
        let fileSize = try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize
      {
        finalReceived = max(finalReceived, Int64(fileSize))
      }
      if item.expectedBytes > 0 {
        finalReceived = max(finalReceived, item.expectedBytes)
      }
      item.receivedBytes = finalReceived
      item.state = .completed
      finishedItem = item
    }
    if let finishedItem {
      onDownloadCompleted?(finishedItem)
    }
  }

  func download(
    _ download: WKDownload, didFailWithError error: Error, resumeData: Data?
  ) {
    fail(download, error: error)
  }
}
