import AppKit
import Foundation
import WebKit

@testable import Orbe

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
