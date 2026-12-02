import Darwin
import Foundation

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

  var progress: Double? {
    guard expectedBytes > 0 else { return nil }
    return min(1, max(0, Double(receivedBytes) / Double(expectedBytes)))
  }
}

/// ダウンロードファイル名の無害化と一意保存先解決（純粋関数＋FS 衝突回避）。
enum BrowserDownloadPath {
  static let maxUniqueCollisionIndex = 100
  private static let maxFilenameUTF8Bytes = 200
  private static let maxPreservedExtensionUTF8Bytes = 32

  /// 初期表示名フォールバック。`http`/`https` のみ `lastPathComponent` を採用し、`blob:`/`data:` 等は `nil` とする。
  static func fallbackFilename(for url: URL?) -> String? {
    guard let url,
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https"
    else { return nil }
    let component = url.lastPathComponent
    return component.isEmpty || component == "/" ? nil : component
  }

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

  /// 既存ファイルおよび進行中ダウンロードの予約済み保存先と衝突しない保存先 URL を解決する。
  /// 連番探索は 100 までとし、超過時は即 UUID サフィックスへフォールバックする。
  static func uniqueDestinationURL(
    in directory: URL, filename: String, excluding reservedURLs: Set<URL> = []
  ) -> URL {
    let safe = sanitizeFilename(filename)
    let fileManager = FileManager.default
    let normalizedReserved = Set(reservedURLs.map { $0.standardizedFileURL.path.lowercased() })
    func isTaken(_ candidate: URL) -> Bool {
      let standardizedPath = candidate.standardizedFileURL.path
      if normalizedReserved.contains(standardizedPath.lowercased())
        || fileManager.fileExists(atPath: candidate.path)
      {
        return true
      }
      var st = stat()
      return lstat(candidate.path, &st) == 0
    }

    let first = directory.appendingPathComponent(safe)
    if !isTaken(first) {
      return first
    }
    let nsName = safe as NSString
    let ext = nsName.pathExtension
    let stem = ext.isEmpty ? safe : nsName.deletingPathExtension
    var index = 1
    while index <= maxUniqueCollisionIndex {
      let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
      let candidate = directory.appendingPathComponent(candidateName)
      if !isTaken(candidate) {
        return candidate
      }
      index += 1
    }
    let unique =
      ext.isEmpty ? "\(stem)-\(UUID().uuidString)" : "\(stem)-\(UUID().uuidString).\(ext)"
    return directory.appendingPathComponent(unique)
  }
}
