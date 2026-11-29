import Foundation
import Observation
import WebKit

/// Console タブのログ種別。
enum BrowserConsoleLevel: String, Equatable, Sendable {
  case log
  case info
  case debug
  case warn
  case error
  case evalInput
  case evalResult
  case evalError
}

/// Console タブのフィルタ条件。
enum BrowserConsoleFilter: String, CaseIterable, Equatable, Sendable {
  case all
  case errors
  case warnings
}

/// Console ログ 1 行。
struct BrowserConsoleEntry: Identifiable, Equatable, Sendable {
  let id: UUID
  let level: BrowserConsoleLevel
  let message: String
  let source: String
  let timestamp: Date
  let countsTowardErrorBadge: Bool
}

/// Network ログ 1 行（`fetch` / `XMLHttpRequest`）。
struct BrowserNetworkEntry: Identifiable, Equatable, Sendable {
  let id: UUID
  let transport: String
  let method: String
  let url: String
  let status: Int
  let statusText: String
  let durationMs: Int
  let aborted: Bool
  let timestamp: Date

  var isFailureError: Bool {
    !aborted && (status == 0 || status >= 500)
  }

  var isClientError: Bool {
    !aborted && (400..<500).contains(status)
  }
}

/// `WKUserContentController` がハンドラを強参照して循環リークするのを防ぐ弱参照プロキシ。
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  private let handler: @MainActor (WKScriptMessage) -> Void

  init(handler: @escaping @MainActor (WKScriptMessage) -> Void) {
    self.handler = handler
    super.init()
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { handler(message) }
    } else {
      DispatchQueue.main.async { [handler] in
        handler(message)
      }
    }
  }
}

/// タブ単位の Console / Network ログと JS 評価・文書世代（`docId`）管理。
@Observable @MainActor
final class BrowserConsoleLog {
  static let messageHandlerName = "orbeConsole"
  static let maxEntries = 500
  static let maxMessageLength = 2048
  static let maxSourceLength = 512
  private static let maxRetiredDocIds = 256

  private enum CommitPhase {
    case idle
    case committedAwaitingDocumentStart(normalizedURL: URL?)
    case documentStartAwaitingCommit
  }

  private(set) var entries: [BrowserConsoleEntry] = []
  private(set) var networkEntries: [BrowserNetworkEntry] = []
  private(set) var errorCount = 0

  @ObservationIgnored private var activeDocId: String?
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

  /// `WKScriptMessage` のペイロードを検証して Console / Network バッファへ反映する。
  func handleScriptMessage(_ body: Any) {
    guard let dict = body as? [String: Any],
      let kind = dict["kind"] as? String,
      let docId = dict["docId"] as? String, !docId.isEmpty
    else { return }

    switch kind {
    case "documentStart":
      guard activeDocId != docId, !retiredDocIds.contains(docId) else { return }
      let incomingNormalized = (dict["url"] as? String)
        .flatMap(URL.init(string:))
        .flatMap(Self.normalizedDocumentURL)
      retireCurrentDocIdIfNeeded()
      activeDocId = docId
      documentGeneration &+= 1
      switch commitPhase {
      case .committedAwaitingDocumentStart(let committedNormalized):
        if let committedNormalized, let incomingNormalized,
          committedNormalized != incomingNormalized
        {
          commitPhase = .documentStartAwaitingCommit
        } else {
          commitPhase = .idle
        }
      case .idle, .documentStartAwaitingCommit:
        commitPhase = .documentStartAwaitingCommit
      }
      resetBuffers()
    case "console":
      guard accepts(docId: docId) else { return }
      let rawLevel = (dict["level"] as? String ?? "log").lowercased()
      let level = Self.consoleLevel(from: rawLevel)
      let message = Self.sanitize(
        dict["message"] as? String ?? "", limit: Self.maxMessageLength)
      let source = Self.sanitize(
        dict["source"] as? String ?? "", limit: Self.maxSourceLength)
      appendConsoleEntry(
        level: level, message: message, source: source, countsTowardErrorBadge: level == .error)
    case "network":
      guard accepts(docId: docId) else { return }
      recordNetworkPayload(dict)
    default:
      break
    }
  }

  /// 非スクリプト文書など `documentStart` が来ない遷移に対する補助クリア。
  /// `documentStart` 受領済み新文書の初期エラーは消さない。
  func handleDidCommit(url: URL? = nil) {
    if case .documentStartAwaitingCommit = commitPhase {
      commitPhase = .idle
      return
    }
    retireCurrentDocIdIfNeeded()
    documentGeneration &+= 1
    commitPhase = .committedAwaitingDocumentStart(
      normalizedURL: url.flatMap(Self.normalizedDocumentURL))
    resetBuffers()
  }

  /// 利用者操作によるクリア（現在タブのログと赤バッジを 0 に戻す）。
  func clear() {
    resetBuffers()
  }

  /// 視覚確認・テスト用にログを直接追加する。
  func appendConsoleEntry(
    level: BrowserConsoleLevel, message: String, source: String = "",
    countsTowardErrorBadge: Bool = false
  ) {
    let entry = BrowserConsoleEntry(
      id: UUID(), level: level,
      message: Self.sanitize(message, limit: Self.maxMessageLength),
      source: Self.sanitize(source, limit: Self.maxSourceLength),
      timestamp: now(),
      countsTowardErrorBadge: countsTowardErrorBadge)
    entries.append(entry)
    if entries.count > Self.maxEntries {
      entries.removeFirst(entries.count - Self.maxEntries)
    }
    if countsTowardErrorBadge {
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
      appendConsoleEntry(
        level: .error, message: summary, source: source, countsTowardErrorBadge: true)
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
    let wrapped = Self.wrappedEvalScript(for: code)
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
    let transport = (dict["transport"] as? String ?? "fetch").lowercased()
    let method = (dict["method"] as? String ?? "GET").uppercased()
    let url = Self.sanitize(dict["url"] as? String ?? "", limit: Self.maxSourceLength)
    let status = (dict["status"] as? NSNumber)?.intValue ?? 0
    let statusText = Self.sanitize(dict["statusText"] as? String ?? "", limit: 128)
    let durationMs = max(0, (dict["durationMs"] as? NSNumber)?.intValue ?? 0)
    let aborted = (dict["aborted"] as? NSNumber)?.boolValue ?? false
    let entry = BrowserNetworkEntry(
      id: UUID(), transport: transport, method: method, url: url,
      status: status, statusText: statusText, durationMs: durationMs,
      aborted: aborted, timestamp: now())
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
            self.appendConsoleEntry(level: .evalResult, message: "undefined")
          } else {
            self.appendConsoleEntry(level: .evalError, message: Self.formatEvalError(error))
          }
        }
        completion?()
      }
    }
  }

  private static func consoleLevel(from raw: String) -> BrowserConsoleLevel {
    switch raw {
    case "error": .error
    case "warn": .warn
    case "info": .info
    case "debug": .debug
    default: .log
    }
  }

  private static func networkFailureMessage(_ entry: BrowserNetworkEntry) -> String {
    if entry.status == 0 {
      let detail = entry.statusText.isEmpty ? "Network error" : entry.statusText
      return "\(entry.method) \(entry.url) — \(detail)"
    }
    let suffix = entry.statusText.isEmpty ? "" : " (\(entry.statusText))"
    return "\(entry.method) \(entry.url) \(entry.status)\(suffix)"
  }

  /// Bidi 書式文字と制御文字（改行 `\n`・タブ `\t` は維持）を除去し、文字数上限へ収める。
  static func sanitize(_ raw: String, limit: Int) -> String {
    var result = ""
    result.reserveCapacity(min(raw.count, limit))
    var count = 0
    for scalar in raw.unicodeScalars {
      if count >= limit { break }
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
