import Foundation
import Observation
import WebKit

/// タブ単位の Console / Network ログと JS 評価・文書世代（`docId`）管理。
@Observable @MainActor
final class BrowserConsoleLog {
  static let messageHandlerName = "orbeConsole"
  static let maxEntries = 500
  static let maxMessageLength = 2048
  static let maxSourceLength = 512
  static let maxDocIdUTF8Bytes = 128
  static let maxMethodLength = 32
  private static let maxKindUTF8Bytes = 32
  private static let maxLevelUTF8Bytes = 16
  private static let maxTransportUTF8Bytes = 16
  private static let maxRetiredDocIds = 256

  struct OriginKey: Equatable, Sendable {
    let scheme: String
    let host: String
    let port: Int
  }

  private enum CommitPhase {
    case idle
    case committedAwaitingDocumentStart(normalizedURL: URL?)
    case documentStartAwaitingCommit(origin: OriginKey?, normalizedURL: URL?)
  }

  private(set) var entries: [BrowserConsoleEntry] = []
  private(set) var networkEntries: [BrowserNetworkEntry] = []
  private(set) var errorCount = 0

  @ObservationIgnored let bfcacheToken = UUID().uuidString
  @ObservationIgnored private var activeDocId: String?
  @ObservationIgnored private var committedOrigin: OriginKey?
  @ObservationIgnored private var commitPhase: CommitPhase = .idle
  @ObservationIgnored private var retiredDocIds: Set<String> = []
  @ObservationIgnored private var retiredDocIdOrder: [String] = []
  @ObservationIgnored private var documentGeneration: UInt64 = 0
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored var onChange: (() -> Void)?

  init(now: @escaping () -> Date = Date.init) {
    self.now = now
  }

  func filteredEntries(filter: BrowserConsoleFilter) -> [BrowserConsoleEntry] {
    switch filter {
    case .all:
      return entries
    case .errors:
      return entries.filter { $0.level == .error || $0.level == .evalError }
    case .warnings:
      return entries.filter { $0.level == .warn }
    }
  }

  /// メインフレーム由来の `WKScriptMessage` のみを受理し、送信元オリジン付きでバッファへ反映する。
  func handleScriptMessage(_ message: WKScriptMessage) {
    guard message.name == Self.messageHandlerName, message.frameInfo.isMainFrame else { return }
    handleScriptPayload(
      message.body,
      senderOrigin: Self.normalizedOrigin(from: message.frameInfo.securityOrigin),
      webViewOrigin: Self.normalizedOrigin(from: message.webView?.url),
      frameURL: message.frameInfo.request.url)
  }

  /// 検証済み送信元オリジンを伴うペイロードを Console / Network バッファへ反映する。
  func handleScriptPayload(
    _ body: Any,
    senderOrigin: OriginKey? = nil,
    webViewOrigin: OriginKey? = nil,
    frameURL: URL? = nil
  ) {
    guard acceptsSenderOrigin(senderOrigin, webViewOrigin: webViewOrigin),
      let dict = body as? [String: Any],
      let kind = dict["kind"] as? String,
      Self.fitsWithinUTF8Bytes(kind, limit: Self.maxKindUTF8Bytes),
      let docId = dict["docId"] as? String,
      !docId.isEmpty, Self.fitsWithinUTF8Bytes(docId, limit: Self.maxDocIdUTF8Bytes)
    else { return }

    switch kind {
    case "documentStart":
      guard activeDocId != docId, !retiredDocIds.contains(docId) else { return }
      let incomingNormalized =
        (frameURL ?? (dict["url"] as? String).flatMap(URL.init(string:)))
        .flatMap(Self.normalizedDocumentURL)
      retireCurrentDocIdIfNeeded()
      activeDocId = docId
      documentGeneration &+= 1
      switch commitPhase {
      case .committedAwaitingDocumentStart(let committedNormalized):
        if let committedNormalized, let incomingNormalized,
          committedNormalized != incomingNormalized
        {
          commitPhase = .documentStartAwaitingCommit(
            origin: senderOrigin, normalizedURL: incomingNormalized)
        } else {
          commitPhase = .idle
        }
      case .idle, .documentStartAwaitingCommit:
        commitPhase = .documentStartAwaitingCommit(
          origin: senderOrigin, normalizedURL: incomingNormalized)
      }
      resetBuffers()
    case "bfcacheRestore":
      guard dict["token"] as? String == bfcacheToken,
        activeDocId != docId, !retiredDocIds.contains(docId)
      else { return }
      let locationNormalized =
        ((dict["url"] as? String).flatMap(URL.init(string:)) ?? frameURL)
        .flatMap(Self.normalizedDocumentURL)
      retireCurrentDocIdIfNeeded()
      activeDocId = docId
      documentGeneration &+= 1
      switch commitPhase {
      case .committedAwaitingDocumentStart:
        commitPhase = .idle
      case .idle, .documentStartAwaitingCommit:
        commitPhase = .documentStartAwaitingCommit(
          origin: senderOrigin, normalizedURL: locationNormalized)
      }
      resetBuffers()
    case "console":
      guard accepts(docId: docId) else { return }
      let rawLevelStr = dict["level"] as? String ?? "log"
      let rawLevel =
        Self.fitsWithinUTF8Bytes(rawLevelStr, limit: Self.maxLevelUTF8Bytes)
        ? rawLevelStr.lowercased() : "log"
      let level = Self.consoleLevel(from: rawLevel)
      let message = dict["message"] as? String ?? ""
      let source = dict["source"] as? String ?? ""
      appendConsoleEntry(level: level, message: message, source: source)
    case "network":
      guard accepts(docId: docId) else { return }
      recordNetworkPayload(dict)
    default:
      break
    }
  }

  /// 非スクリプト文書など `documentStart` が来ない遷移に対する補助クリア。
  /// `documentStart` 受領済み新文書とオリジンおよび正規化 URL の双方が一致する場合のみ初期エラーを保持する。
  func handleDidCommit(url: URL? = nil) {
    let nextOrigin = Self.normalizedOrigin(from: url)
    let nextNormalized = url.flatMap(Self.normalizedDocumentURL)
    committedOrigin = nextOrigin
    if case .documentStartAwaitingCommit(let origin, let awaitingURL) = commitPhase {
      if let origin, let nextOrigin, origin == nextOrigin,
        let awaitingURL, let nextNormalized, awaitingURL == nextNormalized
      {
        commitPhase = .idle
        return
      }
    }
    retireCurrentDocIdIfNeeded()
    documentGeneration &+= 1
    commitPhase = .committedAwaitingDocumentStart(normalizedURL: nextNormalized)
    resetBuffers()
  }

  /// 遷移完了・失敗・WebContent 終了時に未解決の位相待ちを `.idle` へ収束させる。
  func handleNavigationSettled() {
    switch commitPhase {
    case .committedAwaitingDocumentStart, .documentStartAwaitingCommit:
      commitPhase = .idle
    case .idle:
      break
    }
  }

  /// 利用者操作によるクリア（現在タブのログと赤バッジを 0 に戻す）。
  func clear() {
    resetBuffers()
  }

  /// 視覚確認・テスト用にログを直接追加する。赤エラーバッジは `.error` のみへ累計加算する。
  func appendConsoleEntry(level: BrowserConsoleLevel, message: String, source: String = "") {
    let entry = BrowserConsoleEntry(
      id: UUID(), level: level,
      message: Self.sanitize(message, limit: Self.maxMessageLength),
      source: Self.sanitize(source, limit: Self.maxSourceLength),
      timestamp: now())
    entries.append(entry)
    if entries.count > Self.maxEntries {
      entries.removeFirst(entries.count - Self.maxEntries)
    }
    if level == .error {
      errorCount += 1
    }
    onChange?()
  }

  /// 視覚確認・テスト用に Network ログを直接追加する。
  func appendNetworkEntry(_ entry: BrowserNetworkEntry) {
    networkEntries.append(entry)
    if networkEntries.count > Self.maxEntries {
      networkEntries.removeFirst(networkEntries.count - Self.maxEntries)
    }
    if entry.isFailureError {
      let summary = Self.networkFailureMessage(entry)
      let source = "\(entry.transport) · \(entry.durationMs)ms"
      appendConsoleEntry(level: .error, message: summary, source: source)
    } else {
      onChange?()
    }
  }

  /// CSP（`unsafe-eval` 禁止）下でも動作するインライン整形 IIFE で式を評価し、
  /// 複数文・宣言によるパース段階 `SyntaxError` のみ生 `evaluateJavaScript` へ 1 回フォールバックする。
  func evaluateJavaScript(
    _ rawCode: String, in webView: WKWebView, completion: (() -> Void)? = nil
  ) {
    let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !code.isEmpty else {
      completion?()
      return
    }
    let startGeneration = documentGeneration
    let startDocId = activeDocId
    appendConsoleEntry(level: .evalInput, message: code)
    let stripped = Self.stripTrailingSemicolons(code)
    let wrapped = Self.wrappedEvalScript(for: stripped.isEmpty ? code : stripped)
    webView.evaluateJavaScript(wrapped, in: nil, in: .page) { [weak self, weak webView] result in
      DispatchQueue.main.async {
        guard let self,
          self.documentGeneration == startGeneration,
          self.activeDocId == startDocId
        else {
          completion?()
          return
        }
        switch result {
        case .success(let value):
          self.recordWrappedEvalResult(value)
          completion?()
        case .failure(let error):
          if let webView, Self.isParseSyntaxError(error) {
            self.evaluateRawFallback(
              code, in: webView, expectedGeneration: startGeneration, expectedDocId: startDocId,
              completion: completion)
          } else {
            self.appendConsoleEntry(
              level: .evalError, message: Self.formatEvalError(error))
            completion?()
          }
        }
      }
    }
  }

  // MARK: - 内部補助

  private func acceptsSenderOrigin(
    _ senderOrigin: OriginKey?, webViewOrigin: OriginKey?
  ) -> Bool {
    guard committedOrigin != nil || webViewOrigin != nil else { return true }
    guard let senderOrigin else { return false }
    if case .documentStartAwaitingCommit(let pendingOrigin, _) = commitPhase,
      let pendingOrigin, pendingOrigin == webViewOrigin
    {
      return senderOrigin == pendingOrigin
    }
    return senderOrigin == committedOrigin || senderOrigin == webViewOrigin
  }

  private func accepts(docId: String) -> Bool {
    if let activeDocId {
      return activeDocId == docId
    }
    guard !retiredDocIds.contains(docId) else { return false }
    activeDocId = docId
    return true
  }

  private func retireCurrentDocIdIfNeeded() {
    guard let current = activeDocId else { return }
    activeDocId = nil
    if retiredDocIds.insert(current).inserted {
      retiredDocIdOrder.append(current)
      if retiredDocIdOrder.count > Self.maxRetiredDocIds {
        let oldest = retiredDocIdOrder.removeFirst()
        retiredDocIds.remove(oldest)
      }
    }
  }

  private func resetBuffers() {
    let hadState = !entries.isEmpty || !networkEntries.isEmpty || errorCount > 0
    entries.removeAll()
    networkEntries.removeAll()
    errorCount = 0
    if hadState {
      onChange?()
    }
  }

  private func recordNetworkPayload(_ dict: [String: Any]) {
    guard let rawTransportStr = dict["transport"] as? String,
      Self.fitsWithinUTF8Bytes(rawTransportStr, limit: Self.maxTransportUTF8Bytes)
    else { return }
    let rawTransport = rawTransportStr.lowercased()
    guard rawTransport == "fetch" || rawTransport == "xhr" else { return }
    let rawMethod = dict["method"] as? String ?? "GET"
    let cleanedMethod = Self.sanitize(rawMethod, limit: Self.maxMethodLength)
      .replacingOccurrences(of: "\n", with: "")
      .replacingOccurrences(of: "\t", with: "")
      .trimmingCharacters(in: .whitespaces)
      .uppercased()
    let method = cleanedMethod.isEmpty ? "GET" : cleanedMethod
    let url = Self.sanitize(dict["url"] as? String ?? "", limit: Self.maxSourceLength)
    let status = (dict["status"] as? NSNumber)?.intValue ?? 0
    let statusText = Self.sanitize(dict["statusText"] as? String ?? "", limit: 128)
    let durationMs = max(0, (dict["durationMs"] as? NSNumber)?.intValue ?? 0)
    let aborted = (dict["aborted"] as? NSNumber)?.boolValue ?? false
    let isOpaque = (dict["opaque"] as? NSNumber)?.boolValue ?? false
    let entry = BrowserNetworkEntry(
      id: UUID(), transport: rawTransport, method: method, url: url,
      status: status, statusText: statusText, durationMs: durationMs,
      aborted: aborted, isOpaque: isOpaque, timestamp: now())
    appendNetworkEntry(entry)
  }

  private func recordWrappedEvalResult(_ value: Any) {
    guard let dict = value as? [String: Any],
      let ok = dict["ok"] as? Bool,
      let text = dict["text"] as? String
    else {
      appendConsoleEntry(level: .evalResult, message: Self.formatNativeResult(value))
      return
    }
    appendConsoleEntry(level: ok ? .evalResult : .evalError, message: text)
  }

  private func evaluateRawFallback(
    _ code: String, in webView: WKWebView, expectedGeneration: UInt64, expectedDocId: String?,
    completion: (() -> Void)?
  ) {
    webView.evaluateJavaScript(code, in: nil, in: .page) { [weak self] result in
      DispatchQueue.main.async {
        guard let self,
          self.documentGeneration == expectedGeneration,
          self.activeDocId == expectedDocId
        else {
          completion?()
          return
        }
        switch result {
        case .success(let value):
          self.appendConsoleEntry(level: .evalResult, message: Self.formatNativeResult(value))
        case .failure(let error):
          if Self.isUnsupportedResultTypeError(error) {
            self.appendConsoleEntry(level: .evalResult, message: "[Unserializable value]")
          } else {
            self.appendConsoleEntry(level: .evalError, message: Self.formatEvalError(error))
          }
        }
        completion?()
      }
    }
  }
}

extension BrowserConsoleLog {
  /// 巨大文字列へ `.utf8.count` や `.lowercased()` を走らせる前に O(1) 長さ見積りで即座に弾く。
  static func fitsWithinUTF8Bytes(_ raw: String, limit: Int) -> Bool {
    let fastCount = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    guard fastCount <= limit else { return false }
    return raw.utf8.count <= limit
  }

  static func consoleLevel(from raw: String) -> BrowserConsoleLevel {
    switch raw {
    case "error": .error
    case "warn": .warn
    case "info": .info
    case "debug": .debug
    default: .log
    }
  }

  static func networkFailureMessage(_ entry: BrowserNetworkEntry) -> String {
    if entry.status == 0 {
      let detail = entry.statusText.isEmpty ? "Network error" : entry.statusText
      return "\(entry.method) \(entry.url) — \(detail)"
    }
    let suffix = entry.statusText.isEmpty ? "" : " (\(entry.statusText))"
    return "\(entry.method) \(entry.url) \(entry.status)\(suffix)"
  }

  /// Bidi 書式文字と制御文字（改行 `\n`・タブ `\t` は維持）を除去し、文字数上限と走査上限へ収める。
  static func sanitize(_ raw: String, limit: Int) -> String {
    guard limit > 0, !raw.isEmpty else { return "" }
    let maxScanned = limit.multipliedReportingOverflow(by: 4).overflow ? Int.max : limit * 4
    var result = ""
    let capacityHint = raw.utf8.withContiguousStorageIfAvailable(\.count) ?? raw.utf16.count
    result.reserveCapacity(min(capacityHint, maxScanned))
    var count = 0
    var scanned = 0
    for scalar in raw.unicodeScalars {
      if count >= limit || scanned >= maxScanned { break }
      scanned += 1
      let props = scalar.properties
      if props.isBidiControl { continue }
      switch props.generalCategory {
      case .control:
        if scalar == "\n" || scalar == "\t" {
          result.unicodeScalars.append(scalar)
          count += 1
        }
      case .lineSeparator, .paragraphSeparator:
        result.append("\n")
        count += 1
      default:
        result.unicodeScalars.append(scalar)
        count += 1
      }
    }
    return result
  }
}
