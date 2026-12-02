import AppKit
import WebKit

/// タブ 1 枚に対応する WebKit 実行単位。
/// `WKWebView` 1 枚と遷移状態機械・KVO 7 本を所有し、破棄やプロファイル切替時は `invalidate()` で確実に解放する。
@MainActor
final class BrowserTabRuntime: NSObject {
  let tabId: UUID
  let profileId: UUID
  let webView: WKWebView
  let consoleLog = BrowserConsoleLog()
  let dialogQueue = BrowserJSDialogQueue()

  private(set) var isInvalidated = false
  var hasNavigated = false
  var startedFromEmptyTab = false
  var committedPage: CommittedPage?
  var committedURL: URL? { committedPage?.url }
  var lastRequestedURL: URL?
  var pendingNavigation: PendingNavigation?
  var navigationMetadata = NavigationMetadataStore()
  var isProvisionalNavigation: Bool { pendingNavigation != nil }

  var displayURL: BrowserDisplayURL?
  var rawURL: String { displayURL?.raw ?? "" }
  var title: String = ""
  var canGoBack = false
  var canGoForward = false
  var isLoading = false
  var estimatedProgress: Double = 0

  var onStateChange: (() -> Void)?
  var onCommittedNavigation: ((URL, String?) -> Void)?
  var onTitleChange: ((String) -> Void)?
  var onNavigationFinish: (() -> Void)?
  var onDidCommitDocument: ((URL?) -> Void)?
  var onConsoleChange: (() -> Void)?
  var onDialogChange: (() -> Void)?
  var onDownloadRequested: ((WKDownload, String?) -> Void)?
  var onEmptyTabDownloadConverted: (() -> Bool)?
  var storedTabURL: (() -> URL?)?
  var canStartDownload: (() -> Bool)?
  var canPresentJSDialog: (() -> Bool)?
  /// メインフレーム遷移および同一オリジン検証済みダウンロード要求を外部転送または裏遷移遮断で抑止するか。
  /// 第 2 引数は遷移元がメインフレームまたは同一オリジン（自動起動許可）かを表す。
  var shouldInterceptMainFrameNavigation: ((URL, Bool) -> Bool)?
  /// 同一オリジン検証済みの新規ウィンドウ要求（`target="_blank"` 等）をセッションへ委譲する。
  var onOpenNewTabRequest: ((URLRequest) -> Void)?

  private var kvoObservations: [NSKeyValueObservation] = []

  init(tabId: UUID, profileId: UUID, dataStore: WKWebsiteDataStore) {
    self.tabId = tabId
    self.profileId = profileId
    let config = WKWebViewConfiguration()
    config.websiteDataStore = dataStore
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.userContentController.addUserScript(consoleLog.makeBootstrapScript())
    let view = WKWebView(frame: .zero, configuration: config)
    view.autoresizingMask = [.width, .height]
    view.isInspectable = true
    self.webView = view
    super.init()
    let messageHandler = WeakScriptMessageHandler(target: self) { runtime, message in
      guard !runtime.isInvalidated else { return }
      runtime.consoleLog.handleScriptMessage(message)
    }
    view.configuration.userContentController.add(
      messageHandler, contentWorld: .page, name: BrowserConsoleLog.messageHandlerName)
    consoleLog.onChange = { [weak self] in
      guard let self, !self.isInvalidated else { return }
      self.onConsoleChange?()
    }
    dialogQueue.onChange = { [weak self] in
      guard let self, !self.isInvalidated else { return }
      self.onDialogChange?()
    }
    view.navigationDelegate = self
    view.uiDelegate = self
    kvoObservations = [
      view.observe(\.url, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { self?.syncNavigationStateIfValid() }
      },
      view.observe(\.title, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { self?.syncNavigationStateIfValid() }
      },
      view.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { self?.syncNavigationStateIfValid() }
      },
      view.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { self?.syncNavigationStateIfValid() }
      },
      view.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { self?.syncNavigationStateIfValid() }
      },
      view.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { self?.syncNavigationStateIfValid() }
      },
      view.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
        DispatchQueue.main.async { self?.syncNavigationStateIfValid() }
      },
    ]
  }

  deinit {
    for obs in kvoObservations { obs.invalidate() }
  }

  func applyAppearance(_ appearance: NSAppearance) {
    appearance.performAsCurrentDrawingAppearance {
      webView.underPageBackgroundColor = Theme.Color.bgBase
    }
  }

  func applyZoomPercent(_ percent: Int) {
    guard !isInvalidated else { return }
    let target = BrowserZoom.pageZoom(for: percent)
    if abs(webView.pageZoom - target) > 0.0001 {
      webView.pageZoom = target
    }
  }

  func invalidate() {
    guard !isInvalidated else { return }
    isInvalidated = true
    dialogQueue.cancelAll()
    for obs in kvoObservations { obs.invalidate() }
    kvoObservations.removeAll()
    let controller = webView.configuration.userContentController
    controller.removeScriptMessageHandler(
      forName: BrowserConsoleLog.messageHandlerName, contentWorld: .page)
    controller.removeAllUserScripts()
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.removeFromSuperview()
    pendingNavigation = nil
    navigationMetadata.removeAll()
    onStateChange = nil
    onCommittedNavigation = nil
    onTitleChange = nil
    onNavigationFinish = nil
    onDidCommitDocument = nil
    onConsoleChange = nil
    onDialogChange = nil
    onDownloadRequested = nil
    onEmptyTabDownloadConverted = nil
    storedTabURL = nil
    canStartDownload = nil
    canPresentJSDialog = nil
    shouldInterceptMainFrameNavigation = nil
    onOpenNewTabRequest = nil
    consoleLog.onChange = nil
    dialogQueue.onChange = nil
  }

  // MARK: - 遷移操作

  func load(_ url: URL, notify: Bool = true) {
    load(URLRequest(url: url), notify: notify)
  }

  func load(_ request: URLRequest, notify: Bool = true) {
    guard !isInvalidated, let url = request.url else { return }
    hasNavigated = true
    lastRequestedURL = url
    if committedPage == nil {
      applyURLState(url, isSecure: false)
    }
    let initialItem = webView.backForwardList.currentItem
    let allowsSameDocument = allowsSameDocumentLoadCompletion(to: url, in: webView)
    let navigation = webView.load(request)
    beginPendingNavigation(
      PendingNavigation(
        navigation: navigation, requestedURL: url,
        allowsSameDocumentCompletion: allowsSameDocument,
        initialBackForwardItem: initialItem))
    if notify { notifyStateChange() }
  }

  /// ローカル HTML を外部通信なしで読み込む（`visual-check`・テスト用）。
  func loadHTMLString(_ html: String, baseURL: URL?, notify: Bool = true) {
    guard !isInvalidated else { return }
    hasNavigated = true
    lastRequestedURL = nil
    if committedPage == nil, let baseURL {
      applyURLState(baseURL, isSecure: false)
    }
    let initialItem = webView.backForwardList.currentItem
    let navigation = webView.loadHTMLString(html, baseURL: baseURL)
    beginPendingNavigation(
      PendingNavigation(
        navigation: navigation, requestedURL: baseURL ?? URL(string: "about:blank"),
        isLocalHTML: true, allowsInternalBlankLoad: baseURL == nil,
        initialBackForwardItem: initialItem))
    if notify { notifyStateChange() }
  }

  @discardableResult
  func goBack() -> Bool {
    guard !isInvalidated, webView.canGoBack else { return false }
    let initialItem = webView.backForwardList.currentItem
    let targetURL = webView.backForwardList.backItem?.url
    let allowsSameDocument = allowsSameDocumentHistoryCompletion(to: targetURL)
    guard let navigation = webView.goBack() else { return false }
    beginPendingNavigation(
      PendingNavigation(
        navigation: navigation, requestedURL: targetURL,
        allowsSameDocumentCompletion: allowsSameDocument,
        initialBackForwardItem: initialItem))
    return true
  }

  @discardableResult
  func goForward() -> Bool {
    guard !isInvalidated, webView.canGoForward else { return false }
    let initialItem = webView.backForwardList.currentItem
    let targetURL = webView.backForwardList.forwardItem?.url
    let allowsSameDocument = allowsSameDocumentHistoryCompletion(to: targetURL)
    guard let navigation = webView.goForward() else { return false }
    beginPendingNavigation(
      PendingNavigation(
        navigation: navigation, requestedURL: targetURL,
        allowsSameDocumentCompletion: allowsSameDocument,
        initialBackForwardItem: initialItem))
    return true
  }

  @discardableResult
  func reloadPage() -> Bool {
    guard !isInvalidated, hasNavigated else { return false }
    if committedPage == nil, let url = lastRequestedURL {
      load(url)
      return true
    }
    if let committed = committedPage, !committed.isLocalHTML, webView.url != committed.url {
      load(committed.url)
      return true
    }
    let initialItem = webView.backForwardList.currentItem
    if webView.url != nil, let navigation = webView.reload() {
      beginPendingNavigation(
        PendingNavigation(
          navigation: navigation, requestedURL: webView.url ?? committedPage?.url,
          isLocalHTML: committedPage?.isLocalHTML ?? false,
          initialBackForwardItem: initialItem))
      return true
    } else if let url = lastRequestedURL {
      load(url)
      return true
    }
    return false
  }

  var canReloadOrStop: Bool {
    guard !isInvalidated, hasNavigated else { return false }
    if isLoading || webView.isLoading { return true }
    return committedPage != nil || lastRequestedURL != nil || webView.url != nil
  }

  func stopLoading() {
    guard !isInvalidated else { return }
    webView.stopLoading()
    if let pending = pendingNavigation, !pending.didStartProvisional {
      markSuperseded(pending)
      pendingNavigation = nil
      restoreLastRequestedURLToCommitted()
      syncNavigationState()
    }
  }

  @discardableResult
  func reloadOrStop() -> Bool {
    guard !isInvalidated, hasNavigated else { return false }
    if isLoading || webView.isLoading {
      stopLoading()
      return true
    }
    return reloadPage()
  }

  private func syncNavigationStateIfValid() {
    guard !isInvalidated else { return }
    syncNavigationState()
  }
}
