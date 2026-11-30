import WebKit

/// `BrowserTabRuntime` の `WKUIDelegate`（新規ウィンドウ要求とビュー内 JS ダイアログ委譲）。
extension BrowserTabRuntime: WKUIDelegate {
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    guard !isInvalidated,
      navigationAction.targetFrame == nil,
      let url = navigationAction.request.url,
      BrowserURLInput.isValidHTTPNavigationURL(url),
      navigationAction.sourceFrame.isMainFrame
        || isSameOriginAsMainFrame(navigationAction.sourceFrame.securityOrigin)
    else { return nil }
    if shouldInterceptMainFrameNavigation?(url) == true {
      return nil
    }
    lastRequestedURL = url
    let initialItem = webView.backForwardList.currentItem
    let allowsSameDocument = allowsSameDocumentLoadCompletion(to: url, in: webView)
    let navigation = webView.load(navigationAction.request)
    beginPendingNavigation(
      PendingNavigation(
        navigation: navigation, requestedURL: url,
        allowsSameDocumentCompletion: allowsSameDocument,
        initialBackForwardItem: initialItem))
    return nil
  }

  private func dialogOriginHost(for frame: WKFrameInfo) -> String {
    if let host = BrowserURLInput.siteHostKey(for: frame.request.url ?? committedURL ?? webView.url)
    {
      return host
    }
    let securityHost = frame.securityOrigin.host
    return securityHost.isEmpty ? "this page" : securityHost
  }

  func webView(
    _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void
  ) {
    guard !isInvalidated, canPresentJSDialog?() == true else {
      completionHandler()
      return
    }
    dialogQueue.enqueue(
      kind: .alert(message: message), originHost: dialogOriginHost(for: frame)
    ) { _ in
      completionHandler()
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void
  ) {
    guard !isInvalidated, canPresentJSDialog?() == true else {
      completionHandler(false)
      return
    }
    dialogQueue.enqueue(
      kind: .confirm(message: message), originHost: dialogOriginHost(for: frame)
    ) { response in
      switch response {
      case .ok: completionHandler(true)
      case .cancel: completionHandler(false)
      }
    }
  }

  func webView(
    _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?, initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping @MainActor (String?) -> Void
  ) {
    guard !isInvalidated, canPresentJSDialog?() == true else {
      completionHandler(nil)
      return
    }
    dialogQueue.enqueue(
      kind: .prompt(message: prompt, defaultText: defaultText ?? ""),
      originHost: dialogOriginHost(for: frame)
    ) { response in
      switch response {
      case .ok(let text): completionHandler(text ?? "")
      case .cancel: completionHandler(nil)
      }
    }
  }
}
