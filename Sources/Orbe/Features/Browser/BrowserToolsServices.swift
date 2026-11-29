import AppKit
import WebKit

/// ブラウザツール群が OS 外部機能へ触れる唯一の窓口束。
/// テストでは `BrowserToolsServices.makeOverride` 経由で `BrowserToolsServicesFake` へ無条件に張り替え、
/// 実クリップボード・実外部ブラウザ・本物の印刷パネル・Finder への到達を構造上遮断する。
@MainActor
protocol BrowserToolsServing: AnyObject {
  func copyToPasteboard(_ text: String)
  @discardableResult
  func openExternalURL(_ url: URL) -> Bool
  func defaultExternalBrowserName() -> String?
  func printPage(webView: WKWebView, in window: NSWindow?)
  func revealInFinder(_ url: URL)
  func openFolder(_ url: URL)
}

/// 本番環境向けの `BrowserToolsServing` 実装とテスト差し替え入口。
@MainActor
final class BrowserToolsServices: BrowserToolsServing {
  nonisolated(unsafe) static var makeOverride: (@MainActor () -> BrowserToolsServing)?

  static func make() -> BrowserToolsServing {
    makeOverride?() ?? BrowserToolsServices()
  }

  func copyToPasteboard(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }

  @discardableResult
  func openExternalURL(_ url: URL) -> Bool {
    guard BrowserURLInput.isValidHTTPNavigationURL(url) else { return false }
    return NSWorkspace.shared.open(url)
  }

  func defaultExternalBrowserName() -> String? {
    guard let probeURL = URL(string: "https://example.com"),
      let appURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL)
    else { return nil }
    if let ownId = Bundle.main.bundleIdentifier,
      let targetId = Bundle(url: appURL)?.bundleIdentifier,
      ownId == targetId
    {
      return nil
    }
    let raw = FileManager.default.displayName(atPath: appURL.path)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let stripped = raw.hasSuffix(".app") ? String(raw.dropLast(4)) : raw
    return stripped.isEmpty ? nil : stripped
  }

  func printPage(webView: WKWebView, in window: NSWindow?) {
    guard let window else { return }
    let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo.shared
    let operation = webView.printOperation(with: info)
    operation.showsPrintPanel = true
    operation.showsProgressPanel = true
    operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
  }

  func revealInFinder(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  func openFolder(_ url: URL) {
    NSWorkspace.shared.open(url)
  }
}

/// テスト隔離・検証用のインメモリフェイク。OS 側へ一切触れず呼び出し履歴のみ記録する。
@MainActor
final class BrowserToolsServicesFake: BrowserToolsServing {
  private(set) var copiedTexts: [String] = []
  private(set) var openedExternalURLs: [URL] = []
  private(set) var printedWebViewIds: [ObjectIdentifier] = []
  private(set) var revealedURLs: [URL] = []
  private(set) var openedFolderURLs: [URL] = []

  var externalBrowserName: String? = "Safari"
  var openExternalResult = true

  func copyToPasteboard(_ text: String) {
    copiedTexts.append(text)
  }

  @discardableResult
  func openExternalURL(_ url: URL) -> Bool {
    guard BrowserURLInput.isValidHTTPNavigationURL(url) else { return false }
    openedExternalURLs.append(url)
    return openExternalResult
  }

  func defaultExternalBrowserName() -> String? {
    externalBrowserName
  }

  func printPage(webView: WKWebView, in window: NSWindow?) {
    printedWebViewIds.append(ObjectIdentifier(webView))
  }

  func revealInFinder(_ url: URL) {
    revealedURLs.append(url)
  }

  func openFolder(_ url: URL) {
    openedFolderURLs.append(url)
  }
}
