import Foundation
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
  let isOpaque: Bool
  let timestamp: Date

  init(
    id: UUID,
    transport: String,
    method: String,
    url: String,
    status: Int,
    statusText: String,
    durationMs: Int,
    aborted: Bool,
    isOpaque: Bool = false,
    timestamp: Date
  ) {
    self.id = id
    self.transport = transport
    self.method = method
    self.url = url
    self.status = status
    self.statusText = statusText
    self.durationMs = durationMs
    self.aborted = aborted
    self.isOpaque = isOpaque
    self.timestamp = timestamp
  }

  var isFailureError: Bool {
    !aborted && !isOpaque && (status == 0 || status >= 500)
  }

  var isClientError: Bool {
    !aborted && !isOpaque && (400..<500).contains(status)
  }
}

/// `WKUserContentController` がハンドラを強参照して循環リークするのを防ぐ弱参照プロキシ。
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
  private let dispatch: @MainActor (WKScriptMessage) -> Void

  init<Target: AnyObject>(
    target: Target,
    handler: @escaping @MainActor (Target, WKScriptMessage) -> Void
  ) {
    self.dispatch = { [weak target] message in
      guard let target else { return }
      handler(target, message)
    }
    super.init()
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { dispatch(message) }
    } else {
      DispatchQueue.main.async { [dispatch] in
        dispatch(message)
      }
    }
  }
}
