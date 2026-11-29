import Foundation
import Observation
import WebKit

/// ダウンロード項目の進行状態。
enum BrowserDownloadState: Equatable, Sendable {
  case inProgress
  case completed
  case cancelled
  case failed(String)

  var isInProgress: Bool {
    if case .inProgress = self { return true }
    return false
  }
}

/// セッション内で管理するダウンロード 1 件の観測モデル。
struct BrowserDownloadItem: Identifiable, Equatable, Sendable {
  let id: UUID
  let profileId: UUID
  var filename: String
  var destinationURL: URL?
  var receivedBytes: Int64
  var expectedBytes: Int64
  var state: BrowserDownloadState
  let startedAt: Date

  var progress: Double? {
    guard expectedBytes > 0 else { return nil }
    return min(1, max(0, Double(receivedBytes) / Double(expectedBytes)))
  }
}

/// ダウンロードファイル名の無害化と一意保存先解決（純粋関数＋FS 衝突回避）。
enum BrowserDownloadPath {
  private static let maxFilenameUTF8Bytes = 200
  private static let maxPreservedExtensionUTF8Bytes = 32

  /// 提案ファイル名からパス区切り・制御文字・Bidi 文字・先頭ドットを除去して安全な単一ファイル名へ整形する。
  static func sanitizeFilename(_ suggested: String?) -> String {
    guard let suggested else { return "download" }
    let normalizedSlashes = suggested.replacingOccurrences(of: "\\", with: "/")
    let rawLast = normalizedSlashes.split(separator: "/").last.map(String.init) ?? ""
    var filtered = ""
    filtered.reserveCapacity(rawLast.count)
    for scalar in rawLast.unicodeScalars {
      if scalar == "/" || scalar == ":" || scalar == "\\" { continue }
      let props = scalar.properties
      if props.isBidiControl { continue }
      switch props.generalCategory {
      case .control, .lineSeparator, .paragraphSeparator:
        continue
      default:
        filtered.unicodeScalars.append(scalar)
      }
    }
    var trimmed = stripLeadingDotsAndWhitespace(filtered)
    if trimmed.isEmpty { return "download" }
    if trimmed.utf8.count > maxFilenameUTF8Bytes {
      trimmed = truncateFilename(trimmed, maxBytes: maxFilenameUTF8Bytes)
    }
    return trimmed.isEmpty ? "download" : trimmed
  }

  private static func stripLeadingDotsAndWhitespace(_ raw: String) -> String {
    var current = raw
    while true {
      let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed.unicodeScalars.first == "." {
        current = String(trimmed.unicodeScalars.dropFirst())
      } else {
        return trimmed
      }
    }
  }

  private static func truncateFilename(_ name: String, maxBytes: Int) -> String {
    let nsName = name as NSString
    let ext = nsName.pathExtension
    let extBytes = ext.utf8.count
    if !ext.isEmpty, extBytes <= maxPreservedExtensionUTF8Bytes {
      let stem = nsName.deletingPathExtension
      let stemBudget = maxBytes - extBytes - 1
      let truncatedStem = truncateUTF8Bytes(stem, maxBytes: stemBudget)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if !truncatedStem.isEmpty {
        return "\(truncatedStem).\(ext)"
      }
    }
    return truncateUTF8Bytes(name, maxBytes: maxBytes)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func truncateUTF8Bytes(_ text: String, maxBytes: Int) -> String {
    guard maxBytes > 0 else { return "" }
    if text.utf8.count <= maxBytes { return text }
    var result = ""
    var usedBytes = 0
    for character in text {
      let charBytes = character.utf8.count
      if usedBytes + charBytes > maxBytes { break }
      result.append(character)
      usedBytes += charBytes
    }
    return result
  }

  /// 既存ファイルと衝突しない保存先 URL を `name (1).ext` 形式で解決する。
  static func uniqueDestinationURL(in directory: URL, filename: String) -> URL {
    let safe = sanitizeFilename(filename)
    let fileManager = FileManager.default
    let first = directory.appendingPathComponent(safe)
    if !fileManager.fileExists(atPath: first.path) {
      return first
    }
    let nsName = safe as NSString
    let ext = nsName.pathExtension
    let stem = ext.isEmpty ? safe : nsName.deletingPathExtension
    var index = 1
    while index < 10_000 {
      let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
      let candidate = directory.appendingPathComponent(candidateName)
      if !fileManager.fileExists(atPath: candidate.path) {
        return candidate
      }
      index += 1
    }
    let unique =
      ext.isEmpty ? "\(stem)-\(UUID().uuidString)" : "\(stem)-\(UUID().uuidString).\(ext)"
    return directory.appendingPathComponent(unique)
  }
}

/// セッション単位の `WKDownload` 管理とプロファイル削除連動の解放窓口。
@Observable @MainActor
final class BrowserDownloadManager: NSObject, WKDownloadDelegate {
  /// テスト隔離用の保存先上書き。`TestIsolation.beginCase()` が毎テスト `caseDir/downloads` へ張り直す。
  nonisolated(unsafe) static var directoryOverride: URL?

  private(set) var items: [BrowserDownloadItem] = []

  var activeDownloads: [BrowserDownloadItem] {
    items.filter { $0.state.isInProgress }
  }

  var hasFinishedItems: Bool {
    items.contains { !$0.state.isInProgress }
  }

  @ObservationIgnored var onDownloadStarted: ((BrowserDownloadItem) -> Void)?
  @ObservationIgnored var onDownloadCompleted: ((BrowserDownloadItem) -> Void)?
  @ObservationIgnored var onDownloadFailed: ((BrowserDownloadItem) -> Void)?

  @ObservationIgnored private var recordsByDownload: [ObjectIdentifier: ActiveRecord] = [:]
  @ObservationIgnored private var downloadsByItemId: [UUID: WKDownload] = [:]
  @ObservationIgnored private let now: () -> Date

  private final class ActiveRecord {
    let itemId: UUID
    let profileId: UUID
    var observations: [NSKeyValueObservation] = []

    init(itemId: UUID, profileId: UUID) {
      self.itemId = itemId
      self.profileId = profileId
    }

    func invalidateObservations() {
      for obs in observations { obs.invalidate() }
      observations.removeAll()
    }
  }

  init(now: @escaping () -> Date = Date.init) {
    self.now = now
    super.init()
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

  func attach(_ download: WKDownload, profileId: UUID, suggestedName: String? = nil) {
    let itemId = UUID()
    let initialName = BrowserDownloadPath.sanitizeFilename(
      suggestedName ?? download.originalRequest?.url?.lastPathComponent)
    let item = BrowserDownloadItem(
      id: itemId, profileId: profileId, filename: initialName, destinationURL: nil,
      receivedBytes: 0, expectedBytes: -1, state: .inProgress, startedAt: now())
    let record = ActiveRecord(itemId: itemId, profileId: profileId)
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
    download.delegate = self
    onDownloadStarted?(item)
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

  /// 視覚確認・単体検証用に観測項目を直接投入する。
  func appendItemForTesting(_ item: BrowserDownloadItem) {
    items.insert(item, at: 0)
  }

  // MARK: - WKDownloadDelegate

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
    let directory = Self.resolvedDirectory()
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch {
      completionHandler(nil)
      return
    }
    let destination = BrowserDownloadPath.uniqueDestinationURL(
      in: directory, filename: suggestedFilename)
    let expected = response.expectedContentLength
    updateItem(record.itemId) { item in
      item.filename = destination.lastPathComponent
      item.destinationURL = destination
      if expected > 0 {
        item.expectedBytes = expected
      }
    }
    completionHandler(destination)
  }

  func downloadDidFinish(_ download: WKDownload) {
    guard let record = detach(download) else { return }
    var finishedItem: BrowserDownloadItem?
    updateItem(record.itemId) { item in
      if item.expectedBytes > 0 {
        item.receivedBytes = max(item.receivedBytes, item.expectedBytes)
      }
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

  // MARK: - 内部補助

  private func detach(_ download: WKDownload) -> ActiveRecord? {
    download.delegate = nil
    guard let record = recordsByDownload.removeValue(forKey: ObjectIdentifier(download)) else {
      return nil
    }
    record.invalidateObservations()
    downloadsByItemId.removeValue(forKey: record.itemId)
    return record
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
