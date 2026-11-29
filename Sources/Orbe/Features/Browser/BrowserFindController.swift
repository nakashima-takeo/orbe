import Foundation
import Observation
import WebKit

/// ウィンドウ単一の `⌘F` ページ内検索コントローラ。
/// 隔離ワールド（`WKContentWorld`）上で CSS Custom Highlight API を使い、
/// DOM を改変せずブロック内インライン要素跨ぎ検索・全一致／現在一致ハイライト・スクロール追従を行う。
@Observable @MainActor
final class BrowserFindController {
  static let world = WKContentWorld.world(name: "orbe.browser.find")
  static let maxMatches = 2000

  private(set) var isOpen = false
  var query = ""
  private(set) var totalMatches = 0
  private(set) var currentMatchIndex = 0
  private(set) var isTruncated = false
  var focusToken = 0
  var isInputFocused = false

  @ObservationIgnored weak var activeWebView: WKWebView?
  @ObservationIgnored private var findGeneration = 0

  var displayCurrentNumber: Int {
    totalMatches > 0 ? currentMatchIndex + 1 : 0
  }

  func open(for webView: WKWebView?) {
    if let prev = activeWebView, prev !== webView {
      clearHighlights(in: prev)
    }
    activeWebView = webView
    isOpen = true
    focusToken = max(1, focusToken &+ 1)
    if !query.isEmpty {
      performSearch()
    } else {
      resetMatchCounts()
    }
  }

  func updateQuery(_ nextQuery: String, completion: (() -> Void)? = nil) {
    query = nextQuery
    performSearch(completion: completion)
  }

  func findNext(completion: (() -> Void)? = nil) {
    step(delta: 1, completion: completion)
  }

  func findPrevious(completion: (() -> Void)? = nil) {
    step(delta: -1, completion: completion)
  }

  func handleDidCommit(for webView: WKWebView) {
    guard activeWebView === webView else { return }
    findGeneration &+= 1
    resetMatchCounts()
  }

  func handleDidFinish(for webView: WKWebView) {
    guard isOpen, activeWebView === webView, !query.isEmpty else { return }
    performSearch()
  }

  func close(clearingWebView overrideWebView: WKWebView? = nil) {
    let target = overrideWebView ?? activeWebView
    if let target {
      clearHighlights(in: target)
    }
    findGeneration &+= 1
    isOpen = false
    isInputFocused = false
    activeWebView = nil
    resetMatchCounts()
  }

  func clearHighlights(in webView: WKWebView) {
    webView.callAsyncJavaScript(
      Self.clearScript, arguments: [:], in: nil, in: Self.world, completionHandler: nil)
  }

  // MARK: - 内部実行

  private func resetMatchCounts() {
    totalMatches = 0
    currentMatchIndex = 0
    isTruncated = false
  }

  private func performSearch(completion: (() -> Void)? = nil) {
    findGeneration &+= 1
    let gen = findGeneration
    guard let webView = activeWebView else {
      resetMatchCounts()
      completion?()
      return
    }
    guard !query.isEmpty else {
      resetMatchCounts()
      clearHighlights(in: webView)
      completion?()
      return
    }
    let args: [String: Any] = ["query": query, "limit": Self.maxMatches]
    webView.callAsyncJavaScript(
      Self.searchScript, arguments: args, in: nil, in: Self.world
    ) { [weak self] result in
      DispatchQueue.main.async {
        guard let self, self.findGeneration == gen else {
          completion?()
          return
        }
        self.applyScriptResult(result)
        completion?()
      }
    }
  }

  private func step(delta: Int, completion: (() -> Void)? = nil) {
    guard isOpen, !query.isEmpty, let webView = activeWebView else {
      completion?()
      return
    }
    findGeneration &+= 1
    let gen = findGeneration
    let args: [String: Any] = ["query": query, "delta": delta, "limit": Self.maxMatches]
    webView.callAsyncJavaScript(
      Self.stepScript, arguments: args, in: nil, in: Self.world
    ) { [weak self] result in
      DispatchQueue.main.async {
        guard let self, self.findGeneration == gen else {
          completion?()
          return
        }
        self.applyScriptResult(result)
        completion?()
      }
    }
  }

  private func applyScriptResult(_ result: Result<Any, Error>) {
    guard case .success(let value) = result,
      let dict = value as? [String: Any]
    else {
      resetMatchCounts()
      return
    }
    totalMatches = (dict["total"] as? NSNumber)?.intValue ?? 0
    currentMatchIndex = (dict["currentIndex"] as? NSNumber)?.intValue ?? 0
    isTruncated = (dict["truncated"] as? NSNumber)?.boolValue ?? false
  }
}
