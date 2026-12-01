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

  private enum DataStoreKey: Equatable {
    case persistent(UUID)
    case instance(ObjectIdentifier)

    @MainActor
    init(_ store: WKWebsiteDataStore) {
      if let identifier = store.identifier {
        self = .persistent(identifier)
      } else {
        self = .instance(ObjectIdentifier(store))
      }
    }
  }

  private struct SearchOrigin: Equatable {
    let scheme: String
    let host: String
    let port: Int

    @MainActor
    var serialized: String {
      let formattedHost = host.contains(":") ? "[\(host)]" : host
      if port == BrowserTabRuntime.effectivePort(scheme: scheme, port: nil) {
        return "\(scheme)://\(formattedHost)"
      }
      return "\(scheme)://\(formattedHost):\(port)"
    }
  }

  private(set) var isOpen = false
  private(set) var query = ""
  private(set) var totalMatches = 0
  private(set) var currentMatchIndex = 0
  private(set) var isTruncated = false
  private(set) var hasSettledResult = false
  private(set) var focusToken = 0
  var isInputFocused = false

  @ObservationIgnored private weak var activeWebView: WKWebView?
  @ObservationIgnored private var findGeneration = 0
  @ObservationIgnored private var lastSearchDataStore: DataStoreKey?
  @ObservationIgnored private var lastSearchOrigin: SearchOrigin?
  @ObservationIgnored private var hasManualSearchInCurrentDocument = false

  var displayCurrentNumber: Int {
    totalMatches > 0 ? currentMatchIndex + 1 : 0
  }

  func open(for webView: WKWebView?, committedURL: URL?) {
    if isOpen, let webView, activeWebView === webView {
      focusToken = max(1, focusToken &+ 1)
      return
    }
    findGeneration &+= 1
    hasManualSearchInCurrentDocument = false
    if let prev = activeWebView, prev !== webView {
      clearHighlights(in: prev)
    }
    activeWebView = webView
    isOpen = true
    focusToken = max(1, focusToken &+ 1)

    guard let webView else {
      resetMatchCounts()
      return
    }
    let nextStore = DataStoreKey(webView.configuration.websiteDataStore)
    if let lastStore = lastSearchDataStore, lastStore != nextStore {
      query = ""
      lastSearchDataStore = nil
      lastSearchOrigin = nil
    }
    resetMatchCounts()
    if !query.isEmpty,
      let expectedOrigin = autoSearchOrigin(in: webView, committedURL: committedURL)
    {
      performSearch(expectedOrigin: expectedOrigin)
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
    hasManualSearchInCurrentDocument = false
    resetMatchCounts()
  }

  func handleDidFinish(for webView: WKWebView, committedURL: URL?) {
    guard isOpen, activeWebView === webView, !query.isEmpty else { return }
    if hasManualSearchInCurrentDocument { return }
    if let expectedOrigin = autoSearchOrigin(in: webView, committedURL: committedURL) {
      performSearch(expectedOrigin: expectedOrigin)
    } else {
      findGeneration &+= 1
      resetMatchCounts()
      clearHighlights(in: webView)
    }
  }

  func close(clearingWebView overrideWebView: WKWebView? = nil) {
    let target = overrideWebView ?? activeWebView
    if let target {
      clearHighlights(in: target)
    }
    findGeneration &+= 1
    hasManualSearchInCurrentDocument = false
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
    hasSettledResult = false
  }

  private func autoSearchOrigin(in webView: WKWebView, committedURL: URL?) -> SearchOrigin? {
    guard let lastStore = lastSearchDataStore, let lastOrigin = lastSearchOrigin else {
      return nil
    }
    guard DataStoreKey(webView.configuration.websiteDataStore) == lastStore,
      Self.origin(for: committedURL) == lastOrigin
    else { return nil }
    return lastOrigin
  }

  private static func origin(for url: URL?) -> SearchOrigin? {
    guard let url,
      BrowserURLInput.isValidHTTPNavigationURL(url),
      let scheme = url.scheme?.lowercased(),
      let rawHost = url.host,
      let port = BrowserTabRuntime.effectivePort(scheme: scheme, port: url.port)
    else { return nil }
    return SearchOrigin(
      scheme: scheme, host: BrowserTabRuntime.normalizedOriginHost(rawHost), port: port)
  }

  private static func origin(fromScriptOrigin rawOrigin: String?) -> SearchOrigin? {
    guard let rawOrigin, rawOrigin != "null", let url = URL(string: rawOrigin) else {
      return nil
    }
    return origin(for: url)
  }

  private func performSearch(
    expectedOrigin: SearchOrigin? = nil, completion: (() -> Void)? = nil
  ) {
    findGeneration &+= 1
    let gen = findGeneration
    guard let webView = activeWebView else {
      resetMatchCounts()
      completion?()
      return
    }
    guard !query.isEmpty else {
      hasManualSearchInCurrentDocument = false
      resetMatchCounts()
      clearHighlights(in: webView)
      completion?()
      return
    }
    if totalMatches == 0 {
      hasSettledResult = false
    }
    let isManualSearch = expectedOrigin == nil
    if isManualSearch {
      hasManualSearchInCurrentDocument = true
      lastSearchDataStore = DataStoreKey(webView.configuration.websiteDataStore)
      lastSearchOrigin = nil
    }
    let args: [String: Any] = [
      "query": query,
      "limit": Self.maxMatches,
      "expectedOrigin": expectedOrigin?.serialized ?? NSNull(),
    ]
    webView.callAsyncJavaScript(
      Self.searchScript, arguments: args, in: nil, in: Self.world
    ) { [weak self] result in
      DispatchQueue.main.async {
        guard let self, self.findGeneration == gen else {
          completion?()
          return
        }
        self.applyScriptResult(result, updatesOrigin: isManualSearch)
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
    if totalMatches == 0 {
      hasSettledResult = false
    }
    hasManualSearchInCurrentDocument = true
    lastSearchDataStore = DataStoreKey(webView.configuration.websiteDataStore)
    lastSearchOrigin = nil
    let args: [String: Any] = ["query": query, "delta": delta, "limit": Self.maxMatches]
    webView.callAsyncJavaScript(
      Self.stepScript, arguments: args, in: nil, in: Self.world
    ) { [weak self] result in
      DispatchQueue.main.async {
        guard let self, self.findGeneration == gen else {
          completion?()
          return
        }
        self.applyScriptResult(result, updatesOrigin: true)
        completion?()
      }
    }
  }

  private func applyScriptResult(_ result: Result<Any, Error>, updatesOrigin: Bool) {
    guard case .success(let value) = result,
      let dict = value as? [String: Any]
    else {
      resetMatchCounts()
      return
    }
    if (dict["skipped"] as? NSNumber)?.boolValue == true {
      resetMatchCounts()
      return
    }
    if updatesOrigin {
      lastSearchOrigin = Self.origin(fromScriptOrigin: dict["origin"] as? String)
    }
    totalMatches = (dict["total"] as? NSNumber)?.intValue ?? 0
    currentMatchIndex = (dict["currentIndex"] as? NSNumber)?.intValue ?? 0
    isTruncated = (dict["truncated"] as? NSNumber)?.boolValue ?? false
    hasSettledResult = true
  }
}
