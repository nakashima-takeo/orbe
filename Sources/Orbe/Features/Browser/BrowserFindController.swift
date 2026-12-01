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

  private enum SearchOrigin: Equatable {
    case standard(scheme: String, host: String, port: Int)
    case opaque(UUID)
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

  var displayCurrentNumber: Int {
    totalMatches > 0 ? currentMatchIndex + 1 : 0
  }

  func open(for webView: WKWebView?) {
    if isOpen, let webView, activeWebView === webView {
      focusToken = max(1, focusToken &+ 1)
      return
    }
    if let prev = activeWebView, prev !== webView {
      clearHighlights(in: prev)
    }
    activeWebView = webView
    isOpen = true
    focusToken = max(1, focusToken &+ 1)

    guard let webView else {
      resetMatchCounts(settled: false)
      return
    }
    let nextStore = DataStoreKey(webView.configuration.websiteDataStore)
    if let lastStore = lastSearchDataStore, lastStore != nextStore {
      query = ""
      lastSearchDataStore = nil
      lastSearchOrigin = nil
    }
    resetMatchCounts(settled: false)
    if !query.isEmpty, canAutoSearch(in: webView) {
      performSearch()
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
    resetMatchCounts(settled: false)
  }

  func handleDidFinish(for webView: WKWebView) {
    guard isOpen, activeWebView === webView, !query.isEmpty else { return }
    if canAutoSearch(in: webView) {
      performSearch()
    } else {
      resetMatchCounts(settled: false)
      clearHighlights(in: webView)
    }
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
    resetMatchCounts(settled: false)
  }

  func clearHighlights(in webView: WKWebView) {
    webView.callAsyncJavaScript(
      Self.clearScript, arguments: [:], in: nil, in: Self.world, completionHandler: nil)
  }

  // MARK: - 内部実行

  private func resetMatchCounts(settled: Bool) {
    totalMatches = 0
    currentMatchIndex = 0
    isTruncated = false
    hasSettledResult = settled
  }

  private func canAutoSearch(in webView: WKWebView) -> Bool {
    guard let lastStore = lastSearchDataStore, let lastOrigin = lastSearchOrigin else {
      return false
    }
    return DataStoreKey(webView.configuration.websiteDataStore) == lastStore
      && Self.origin(for: webView) == lastOrigin
  }

  private func recordSearchContext(for webView: WKWebView) {
    lastSearchDataStore = DataStoreKey(webView.configuration.websiteDataStore)
    lastSearchOrigin = Self.origin(for: webView)
  }

  private static func origin(for webView: WKWebView) -> SearchOrigin {
    guard let url = webView.url,
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = BrowserURLInput.normalizedHost(for: url),
      let port = BrowserTabRuntime.effectivePort(scheme: scheme, port: url.port)
    else {
      return .opaque(UUID())
    }
    return .standard(scheme: scheme, host: host, port: port)
  }

  private func performSearch(completion: (() -> Void)? = nil) {
    findGeneration &+= 1
    let gen = findGeneration
    guard let webView = activeWebView else {
      resetMatchCounts(settled: false)
      completion?()
      return
    }
    guard !query.isEmpty else {
      resetMatchCounts(settled: false)
      clearHighlights(in: webView)
      completion?()
      return
    }
    if totalMatches == 0 {
      hasSettledResult = false
    }
    recordSearchContext(for: webView)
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
    if totalMatches == 0 {
      hasSettledResult = false
    }
    recordSearchContext(for: webView)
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
      resetMatchCounts(settled: false)
      return
    }
    totalMatches = (dict["total"] as? NSNumber)?.intValue ?? 0
    currentMatchIndex = (dict["currentIndex"] as? NSNumber)?.intValue ?? 0
    isTruncated = (dict["truncated"] as? NSNumber)?.boolValue ?? false
    hasSettledResult = true
  }
}
